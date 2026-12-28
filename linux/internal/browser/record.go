package browser

import (
	"cmp"
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/chromedp/cdproto/cdp"
	cdplog "github.com/chromedp/cdproto/log"
	"github.com/chromedp/cdproto/network"
	cdppage "github.com/chromedp/cdproto/page"
	"github.com/chromedp/cdproto/runtime"
	"github.com/chromedp/chromedp"
	"golang.org/x/net/publicsuffix"
)

// The running record of a page for problem reports (docs/requirements/feedback-intake.md FR-1446c), with the Mac's
// limits (macos/App/Browser/PageRecord.swift): in memory only, sent only inside a report, and made without changing
// anything the page can see.
const (
	recordLimit  = 300  // events of what went fine
	troubleLimit = 200  // and, apart from them, of what didn't
	maxWaiting   = 200  // requests without an end
	perSecond    = 100  // requests recorded a second, of each of the two
	maxEventText = 2000 // the longest text an event keeps
	// keptFor is how long a closed page's record stays, of at most maxClosedPages pages.
	keptFor        = 30 * time.Minute
	maxClosedPages = 10
	// maxErrorBody is the longest refusal looked into for its error codes.
	maxErrorBody = 64 << 10
	recordTime   = "2006-01-02T15:04:05.000Z"
)

// event is one line of the record (contract feedback-intake.md, a page's "record").
type event struct {
	Time    string `json:"time"`
	Kind    string `json:"kind"`
	Address string `json:"address,omitempty"`
	Method  string `json:"method,omitempty"`
	Status  int64  `json:"status,omitempty"`
	Type    string `json:"type,omitempty"`
	MS      int64  `json:"ms,omitempty"`
	Bytes   int64  `json:"bytes,omitempty"`
	Text    string `json:"text,omitempty"`
}

func (e event) trouble() bool {
	return e.Status >= 400 || e.Kind == "error" || e.Kind == "blocked" || e.Kind == "ended" || strings.HasPrefix(e.Text, "failed")
}

// asked is a request the page made that has no end yet.
type asked struct {
	event
	began    time.Time
	frame    bool // another site's frame asked
	answered bool
}

type record struct {
	mu      sync.Mutex
	events  []event
	counts  map[bool]int
	dropped int
	waiting map[network.RequestID]*asked
	since   time.Time // Claude's last action began
	second  time.Time
	inOne   map[bool]int
	secrets []string
}

func newRecord() *record {
	return &record{counts: map[bool]int{}, waiting: map[network.RequestID]*asked{}, inOne: map[bool]int{}}
}

func (r *record) add(e event) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.keep(e)
}

// keep adds an event, dropping the oldest of its sort when there are too many. The caller holds mu.
func (r *record) keep(e event) {
	e.Text = cutText(e.Text, maxEventText)
	bad := e.trouble()
	r.events = append(r.events, e)
	r.counts[bad]++
	if limit := map[bool]int{true: troubleLimit, false: recordLimit}[bad]; r.counts[bad] > limit {
		i := slices.IndexFunc(r.events, func(x event) bool { return x.trouble() == bad })
		r.events = slices.Delete(r.events, i, i+1)
		r.counts[bad]--
		r.dropped++
	}
}

func now() string { return time.Now().UTC().Format(recordTime) }

// acts notes that an action of Claude's begins: what the page asks for from now on may be its doing.
func (r *record) acts() {
	r.mu.Lock()
	r.since = time.Now()
	r.mu.Unlock()
}

// typedSecret keeps what Claude typed into a password or code field, so that the relay blanks it in a report.
func (r *record) typedSecret(s string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if s == "" || slices.Contains(r.secrets, s) {
		return
	}
	if r.secrets = append(r.secrets, s); len(r.secrets) > 50 {
		r.secrets = r.secrets[1:]
	}
}

// listen follows one target's events: the page's own, or that of a frame that runs elsewhere. It runs on the
// goroutine that reads Chromium's messages. codes reads the error codes of a refusal and then ends it.
func (r *record) listen(ev any, page cdp.FrameID, frame bool, codes func(id network.RequestID, end func(codes string))) {
	switch e := ev.(type) {
	case *network.EventRequestWillBeSent:
		r.asks(e, page, frame)
	case *network.EventResponseReceived:
		r.mu.Lock()
		if a := r.waiting[e.RequestID]; a != nil && e.Response != nil {
			a.answered, a.Status, a.Text = true, e.Response.Status, cutText(e.Response.MimeType, 100)
		}
		r.mu.Unlock()
	case *network.EventLoadingFinished:
		r.mu.Lock()
		a, refused := r.waiting[e.RequestID], false
		if a != nil {
			a.Bytes = int64(e.EncodedDataLength)
			refused = a.Status >= 400 && (a.Type == "xhr" || a.Type == "fetch") && a.Bytes <= maxErrorBody
		}
		r.mu.Unlock()
		if refused {
			codes(e.RequestID, func(found string) { r.ends(e.RequestID, found) })
			return
		}
		r.ends(e.RequestID, "")
	case *network.EventLoadingFailed:
		why := "failed: " + e.ErrorText
		if e.Canceled {
			why = "given up by the page"
		}
		if e.BlockedReason != "" {
			why = "failed: blocked, " + string(e.BlockedReason)
		}
		r.ends(e.RequestID, why)
	case *cdplog.EventEntryAdded:
		// Refused requests are in the record already. A script's own errors aren't told here, nor asked for: a page
		// can tell when they are (Runtime.enable).
		if x := e.Entry; x != nil && x.Source != cdplog.EntrySourceNetwork && x.Level == cdplog.EntryLevelError {
			kind := "error"
			if x.Source == cdplog.EntrySourceSecurity {
				kind = "blocked"
			}
			r.add(event{Time: now(), Kind: kind, Address: shownAddress(x.URL), Text: shownText(x.Text), Type: string(x.Source)})
		}
	case *runtime.EventBindingCalled:
		var said struct{ Kind, Text string }
		if e.Name == watcher && json.Unmarshal([]byte(e.Payload), &said) == nil {
			r.add(event{Time: now(), Kind: cutText(said.Kind, 20), Text: said.Text})
		}
	case *cdppage.EventFrameNavigated:
		if !frame && e.Frame != nil && e.Frame.ID == page {
			r.add(event{Time: now(), Kind: "commit", Address: shownAddress(e.Frame.URL)})
		}
	}
}

func (r *record) asks(e *network.EventRequestWillBeSent, page cdp.FrameID, frame bool) {
	if e.Request == nil || strings.HasPrefix(e.Request.URL, "data:") || strings.HasPrefix(e.Request.URL, "blob:") {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.waiting[e.RequestID] != nil {
		return // a redirect goes on under the same number: the address asked for first counts
	}
	if len(r.waiting) >= maxWaiting {
		var oldest network.RequestID
		for id, a := range r.waiting {
			if oldest == "" || a.began.Before(r.waiting[oldest].began) {
				oldest = id
			}
		}
		delete(r.waiting, oldest)
		r.dropped++
	}
	a := &asked{frame: frame, began: time.Now(), event: event{
		Time: now(), Kind: "request", Address: shownAddress(e.Request.URL), Method: cutText(e.Request.Method, 16), Type: strings.ToLower(string(e.Type)),
	}}
	if e.Type == network.ResourceTypeDocument {
		a.Kind, a.Type = "load", "page"
		if a.frame = frame || e.FrameID != page; a.frame {
			a.Type = "frame"
		}
	}
	r.waiting[e.RequestID] = a
}

// ends moves a request into the record. What came fine is left out when it says nothing about what broke: a
// picture's, a font's, and what a frame of another site asked for.
func (r *record) ends(id network.RequestID, said string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	a := r.waiting[id]
	if a == nil {
		return
	}
	delete(r.waiting, id)
	e := a.event
	e.MS = time.Since(a.began).Milliseconds()
	if said != "" {
		e.Text = strings.TrimPrefix(e.Text+"; "+said, "; ")
		if strings.HasPrefix(said, "failed") || strings.HasPrefix(said, "given up") {
			e.Text = said
		}
	}
	bad := e.trouble()
	if !bad && (a.frame || e.Type == "image" || e.Type == "font" || e.Type == "media") {
		return
	}
	if a.frame && e.Kind != "load" {
		e.Type += " in a frame"
	}
	if time.Since(r.second) >= time.Second {
		r.second, r.inOne = time.Now(), map[bool]int{}
	}
	if r.inOne[bad]++; r.inOne[bad] > perSecond {
		r.dropped++
		return
	}
	r.keep(e)
}

// unanswered are the requests that Claude's last action may have brought and that the site hasn't answered, the
// oldest first: the page's documents and its scripts' requests.
func (r *record) unanswered() []asked {
	r.mu.Lock()
	defer r.mu.Unlock()
	var out []asked
	for _, a := range r.waiting {
		if !a.answered && !r.since.IsZero() && !a.began.Before(r.since) && (a.Kind == "load" || a.Type == "xhr" || a.Type == "fetch") {
			out = append(out, *a)
		}
	}
	slices.SortFunc(out, func(a, b asked) int { return a.began.Compare(b.began) })
	return out
}

// stillWaiting says what the page waits for, in words for Claude, and notes in the record that an answer to Claude left
// meanwhile. Empty: nothing.
func (r *record) stillWaiting(list []asked) string {
	if len(list) == 0 {
		return ""
	}
	var each []string
	for i, a := range list {
		if i == 3 {
			each = append(each, fmt.Sprintf("%d more", len(list)-3))
			break
		}
		to := a.Address
		if u, err := url.Parse(to); err == nil {
			to = u.Host + u.Path
		}
		each = append(each, fmt.Sprintf("%s %s (%.1f s so far)", a.Method, cutText(to, 200), time.Since(a.began).Seconds()))
	}
	said := strings.Join(each, "; ")
	r.add(event{Time: now(), Kind: "waiting", Text: "Latchkey answered while the site hadn't: " + said})
	return "The page still waits for the site's answer to " + said + "."
}

// sameSite keeps the requests to the page's own site: what an ad or a counter waits for says nothing about it.
func sameSite(list []asked, page string) []asked {
	of := func(address string) string {
		u, err := url.Parse(address)
		if err != nil {
			return ""
		}
		if r, err := publicsuffix.EffectiveTLDPlusOne(u.Hostname()); err == nil {
			return r
		}
		return u.Hostname()
	}
	return slices.DeleteFunc(list, func(a asked) bool { return of(a.Address) != of(page) })
}

// reported is the record as a report holds it, the oldest first, with the requests that have no end so far.
func (r *record) reported() (events []event, dropped int, secrets []string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	out := slices.Clone(r.events)
	for _, a := range r.waiting {
		e := a.event
		e.MS = time.Since(a.began).Milliseconds()
		e.Text = "no answer yet"
		if a.answered {
			e.Text = "answered, and still coming"
		}
		out = append(out, e)
	}
	slices.SortStableFunc(out, func(a, b event) int { return cmp.Compare(a.Time, b.Time) })
	return out, r.dropped, slices.Clone(r.secrets)
}

func cutText(s string, most int) string {
	if len(s) <= most { // as many characters at most
		return s
	}
	if r := []rune(s); len(r) > most {
		return string(r[:most]) + cutMark
	}
	return s
}

// shownAddress is an address without its query's values, its fragment, and a name or password.
func shownAddress(address string) string {
	if len(address) > maxEventText {
		address = strings.ToValidUTF8(address[:maxEventText], "")
	}
	u, err := url.Parse(address)
	if err != nil {
		if i := strings.IndexAny(address, "?#"); i >= 0 {
			address = address[:i]
		}
		return address
	}
	u.User, u.Fragment, u.RawFragment = nil, "", ""
	if u.RawQuery != "" {
		parts := strings.FieldsFunc(u.RawQuery, func(c rune) bool { return c == '&' || c == ';' })
		for i, p := range parts {
			name, _, valued := strings.Cut(p, "=")
			if !valued { // it may be a value alone
				parts[i] = cutMark
				continue
			}
			parts[i] = name + "=" + cutMark
		}
		u.RawQuery = strings.Join(parts, "&")
	}
	return u.String()
}

var addressIn = regexp.MustCompile(`[a-zA-Z][a-zA-Z0-9+.-]{1,20}://[^\s"'<>]*[^\s"'<>,.;)]`)

// shownText is a text of Chromium's with the addresses in it as shownAddress gives them.
func shownText(s string) string {
	return addressIn.ReplaceAllStringFunc(cutText(s, maxEventText), shownAddress)
}

var (
	codeKeys = map[string]bool{
		"code": true, "errorcode": true, "error": true, "errors": true, "errorkey": true, "errortype": true, "type": true,
		"reason": true, "subcode": true, "errorreason": true, "key": true, "status": true,
	}
	// codeLike is a name a program gives an error: words, each at most 24 characters, joined by _ . : -
	codeLike = regexp.MustCompile(`^_*[A-Za-z][A-Za-z0-9]{0,23}(?:[_.:-]{1,2}[A-Za-z0-9]{1,24}){0,9}$`)
)

// errorCodes finds the codes a refusal's JSON names its errors by. Nothing else of it is kept: no message, and
// nothing with more digits than such a name has, which could be a person's or a sign-in's.
func errorCodes(body []byte) string {
	var tree any
	if json.Unmarshal(body, &tree) != nil {
		return ""
	}
	var found []string
	left := 2000
	var walk func(key string, v any, depth int)
	walk = func(key string, v any, depth int) {
		if left--; left < 0 || depth > 8 || len(found) >= 8 {
			return
		}
		says := ""
		switch x := v.(type) {
		case map[string]any:
			keys := make([]string, 0, len(x))
			for k := range x {
				keys = append(keys, k)
			}
			slices.Sort(keys)
			for _, k := range keys {
				walk(k, x[k], depth+1)
			}
		case []any:
			for _, y := range x {
				walk(key, y, depth+1)
			}
		case string:
			digits := 0
			for _, c := range x {
				if c >= '0' && c <= '9' {
					digits++
				}
			}
			if len(x) <= 80 && digits <= 4 && codeLike.MatchString(x) {
				says = x
			}
		case float64:
			if x > 0 && x < 100_000 && x == float64(int(x)) {
				says = fmt.Sprint(int(x))
			}
		}
		if says != "" && codeKeys[strings.ToLower(strings.ReplaceAll(key, "_", ""))] {
			if s := key + "=" + says; !slices.Contains(found, s) {
				found = append(found, s)
			}
		}
	}
	walk("", tree, 0)
	return strings.Join(found, ", ")
}

// follow is a target's listener for the record. session is the target's own connection.
func (p *webPage) follow(ev any, session func() context.Context, frame bool) {
	p.mu.Lock()
	page := cdp.FrameID(p.id)
	p.mu.Unlock()
	p.record.listen(ev, page, frame, func(id network.RequestID, end func(string)) {
		go func() { // the goroutine that reads Chromium's messages can't ask it anything
			ctx, cancel := context.WithTimeout(session(), 2*time.Second)
			defer cancel()
			res, err := chromedp.Call(ctx, network.GetResponseBody, network.GetResponseBodyParams{RequestID: id})
			if err != nil {
				end("")
				return
			}
			if codes := errorCodes(res.Body); codes != "" {
				end("error codes: " + codes)
				return
			}
			end("")
		}()
	})
}

// watcher is the function through which page.js tells of the clicks and keys that arrive. Only Latchkey's own world
// has it.
const watcher = "__lkSaw"

// watch has the document that inner is in, and the frame's own, tell what clicks and keys arrive from now on, which
// element got them, whether a form was sent, and when the keyboard goes away. A document that a page goes on to tells
// nothing until Claude acts in it. What keeps it from working is no trouble of the page's.
func (p *webPage) watch(ctx context.Context, f *frame, inner string) {
	var ok bool
	if err := f.call(ctx, &ok, "watch", inner); err != nil {
		return
	}
	c, cancel := within(f.session, ctx)
	defer cancel()
	// Chromium gives the function to the worlds that exist now, and only when it is new.
	_, _ = chromedp.Call(c, runtime.RemoveBinding, runtime.RemoveBindingParams{Name: watcher})
	_, err := chromedp.Call(c, runtime.AddBinding, runtime.AddBindingParams{Name: watcher, ExecutionContextName: "latchkey"})
	if err != nil {
		p.logger.Warn("what a page does with clicks and keys isn't recorded", "err", err)
	}
}

// reportPage describes a page of Claude's for a problem report (contract feedback-intake.md).
type reportPage struct {
	Name    string   `json:"name"`
	Where   string   `json:"where"`
	Address string   `json:"address"`
	Title   string   `json:"title"`
	Closed  string   `json:"closed,omitempty"`
	Record  []event  `json:"record"`
	Dropped int      `json:"record_dropped"`
	Secrets []string `json:"secrets,omitempty"` // the relay blanks them in the report and takes them out
}

// closed is a page that is no longer open, kept for a report.
type closedPage struct {
	page *webPage
	at   time.Time
}

// remember keeps a closed page's record for a while. The caller holds mu.
func (b *Browser) remember(p *webPage) {
	b.closed = append(b.closed, closedPage{p, time.Now()})
	b.forget()
}

// forget drops what is too old or too much. The caller holds mu.
func (b *Browser) forget() {
	b.closed = slices.DeleteFunc(b.closed, func(c closedPage) bool { return time.Since(c.at) > keptFor })
	if n := len(b.closed) - maxClosedPages; n > 0 {
		b.closed = slices.Delete(b.closed, 0, n)
	}
}

// Report describes the pages named that are open or were closed in the last 30 minutes, for this server's part of a
// problem report, and says which are neither.
func (b *Browser) Report(names []string) (pages []json.RawMessage, notes []string) {
	b.mu.Lock()
	b.forget()
	found := map[string]closedPage{}
	for _, c := range b.closed {
		found[c.page.name] = c
	}
	for n, p := range b.pages {
		found[n] = closedPage{page: p}
	}
	b.mu.Unlock()
	for _, n := range names {
		c, ok := found[n]
		if !ok {
			notes = append(notes, "page "+n+" isn't open any more")
			continue
		}
		p := c.page
		out := reportPage{Name: n, Where: "own"}
		if !c.at.IsZero() {
			out.Closed = c.at.UTC().Format(recordTime)
		}
		p.mu.Lock()
		out.Address, out.Title = b.hidden.text(shownAddress(p.url)), b.hidden.text(oneLine(p.title, 300))
		p.mu.Unlock()
		out.Record, out.Dropped, out.Secrets = p.record.reported()
		for i := range out.Record {
			out.Record[i].Address, out.Record[i].Text = b.hidden.text(out.Record[i].Address), b.hidden.text(out.Record[i].Text)
		}
		raw, err := json.Marshal(out)
		if err != nil {
			notes = append(notes, "page "+n+" couldn't be described")
			continue
		}
		pages = append(pages, raw)
	}
	return pages, notes
}
