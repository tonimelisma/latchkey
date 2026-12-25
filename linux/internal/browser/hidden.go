package browser

import (
	"fmt"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf16"

	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

const (
	// How long a code is blanked out: past that its few digits are ordinary ones again on other pages.
	// A password is blanked as long as the program, and so any page it was typed into, runs.
	codeHidden = 10 * time.Minute

	// leastHidden is the shortest value, and piece of one, that is blanked: a shorter one would blank
	// ordinary words.
	leastHidden = 4
	// cutMark is where an answer cuts a page's text, so a piece of a value beside it is found.
	cutMark = "…"
	blanked = "•••"
)

// hidden is the passwords and codes typed for Claude, in memory only. It keeps a page that shows
// what was typed from showing it to Claude.
type hidden struct {
	mu     sync.Mutex
	values map[string]secret
}

type secret struct {
	until             time.Time // zero: never over
	whole, head, tail *regexp.Regexp
}

// add hides a value for life, or as long as the program runs when that is 0.
func (h *hidden) add(value string, life time.Duration) {
	chars := []rune(value)
	if len(chars) < leastHidden {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.values == nil {
		h.values = map[string]secret{}
	}
	s, known := h.values[value]
	if !known {
		s = newSecret(chars)
	}
	if life > 0 {
		s.until = time.Now().Add(life)
	} else {
		s.until = time.Time{}
	}
	h.values[value] = s
}

// newSecret finds a value however a page writes it, and the beginning or end of it that is left where
// an answer cuts the page's text.
func newSecret(chars []rune) secret {
	each := make([]string, len(chars))
	for i, c := range chars {
		each[i] = written(c)
	}
	s := secret{whole: regexp.MustCompile(strings.Join(each, ""))}
	each = each[:len(each)-1]
	// A long value's pieces are looked for up to a length that a pattern can be nested to.
	const most = 150
	first, last := each[:min(len(each), most)], make([]string, 0, most)
	for _, c := range chars[max(1, len(chars)-most):] {
		last = append(last, written(c))
	}
	head := strings.Join(first[:min(leastHidden, len(first))], "")
	if n := len(first) - leastHidden; n > 0 { // abcd(?:e(?:f)?)?
		head += "(?:" + strings.Join(first[leastHidden:], "(?:") + strings.Repeat(")?", n)
	}
	tail := ""
	if n := len(last) - leastHidden; n > 0 { // (?:(?:b)?c)?defg
		tail = strings.Repeat("(?:", n)
		for _, p := range last[:n] {
			tail += p + ")?"
		}
		last = last[n:]
	}
	tail += strings.Join(last, "")
	// The cut can go through a character that is written as several.
	if len(chars) > leastHidden {
		s.head = regexp.MustCompile(head + `(?:[%&\\][^\s…]{0,8})?` + cutMark)
		s.tail = regexp.MustCompile(cutMark + `[^\s…]{0,8}?` + tail)
	}
	return s
}

// written is a pattern for one character in the ways a page, an address or an answer writes it: in
// an address (%26, + for a space), in HTML (&amp; &#38; &#x26;), in a script (\u0026, \x26, \"), or
// as it is. That one comes last, so that &amp; isn't taken for & with "amp;" left over.
func written(c rune) string {
	var ways []string
	percent := ""
	for _, b := range []byte(string(c)) {
		percent += fmt.Sprintf("%%(?:25)*(?i:%02x)", b)
	}
	ways = append(ways, percent, fmt.Sprintf(`&#0*%d;?`, c), fmt.Sprintf(`(?i:&#x0*%x;?)`, c))
	if name := map[rune]string{'&': "amp", '<': "lt", '>': "gt", '"': "quot", '\'': "apos"}[c]; name != "" {
		ways = append(ways, "&"+name+";?")
	}
	units := ""
	for _, u := range utf16.Encode([]rune{c}) {
		units += fmt.Sprintf(`\\+(?i:u%04x)`, u)
	}
	ways = append(ways, units, fmt.Sprintf(`\\+(?i:u0*%x|u\{0*%x\})`, c, c))
	if c < 0x100 {
		ways = append(ways, fmt.Sprintf(`\\+(?i:x%02x)`, c))
	}
	if unicode.IsSpace(c) {
		ways = append(ways, `\+`, `%(?:25)*(?i:2b)`, `\s+`) // + is encoded again in an address inside another
	} else {
		ways = append(ways, `\\*`+regexp.QuoteMeta(string(c)))
	}
	return "(?:" + strings.Join(ways, "|") + ")"
}

// live are the values still hidden, the longest first: blanking "abcd" in "abcdef" would leave "ef".
func (h *hidden) live() []secret {
	h.mu.Lock()
	defer h.mu.Unlock()
	values := make([]string, 0, len(h.values))
	for v, s := range h.values {
		if !s.until.IsZero() && time.Now().After(s.until) {
			delete(h.values, v)
			continue
		}
		values = append(values, v)
	}
	slices.SortFunc(values, func(a, b string) int { return len(b) - len(a) })
	out := make([]secret, len(values))
	for i, v := range values {
		out[i] = h.values[v]
	}
	return out
}

func (h *hidden) text(t string) string {
	list := h.live()
	for _, s := range list {
		t = s.whole.ReplaceAllString(t, blanked)
	}
	for _, s := range list {
		if s.head != nil {
			t = s.head.ReplaceAllString(t, blanked+cutMark)
			t = s.tail.ReplaceAllString(t, cutMark+blanked)
		}
	}
	return t
}

// in reports whether a text shows any of the values.
func (h *hidden) in(t string) bool {
	return slices.ContainsFunc(h.live(), func(s secret) bool { return s.whole.MatchString(t) })
}

func (h *hidden) blank(r tools.Result) tools.Result {
	for _, c := range r.Content {
		if t, ok := c["text"].(string); ok {
			c["text"] = h.text(t)
		}
	}
	return r
}
