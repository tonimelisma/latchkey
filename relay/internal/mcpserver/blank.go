package mcpserver

import (
	"encoding/json"
	"regexp"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/tonimelisma/latchkey/relay/reports"
)

// secretPattern is one kind of secret found in any text of a report, answers included (cat
// .env, a credentials file, a header in a command; security review 2026-11-25). A match keeps
// its first group (a secret's name) and the rest becomes "(blanked)".
//
// Every match begins with one of starts, so the regexp runs only where one does, anchored there:
// Go's regexp ran the key=value pattern over whole texts at 0.2 to 2 MB/s, and a report over a
// busy day spent 50 s in it (measured 2026-11-29; feedback took 24 to 68 s in real use). The
// scan finds exactly what the regexp over the whole text finds (TestBlankSecretsMatchesTheRegexps).
type secretPattern struct {
	whole *regexp.Regexp // the pattern over the whole text
	at    *regexp.Regexp // the same, anchored at the start of what it is given
	// starts are the texts a match begins with, in lower case when fold.
	starts []string
	// fold: the pattern ignores case. Go folds two letters outside ASCII onto letters of the
	// starts (the Kelvin sign onto k, the long s onto s): a text with one of them is matched
	// whole, as the scan lowers ASCII letters only.
	fold bool
	// word: the match begins a word (the pattern's leading \b).
	word bool
	// plain: the whole pattern is fast already (it begins with one literal text, which Go's
	// regexp looks for first), so it runs as it is.
	plain bool
}

func newSecretPattern(flags, start, rest string, starts []string, word, plain bool) secretPattern {
	b := ""
	if word {
		b = `\b`
	}
	return secretPattern{
		whole:  regexp.MustCompile(flags + `(` + b + start + `)` + rest),
		at:     regexp.MustCompile(flags + `\A(` + start + `)` + rest),
		starts: starts, fold: flags != "", word: word, plain: plain,
	}
}

// secretInText are the secrets found by their shape, in the order they are blanked: the value
// after a secret's name, a credential after its scheme, cloud and chat keys, Google's OAuth
// access tokens and JWTs (problem reports of 2026-11-29 held both in the clear), and private
// key blocks.
var secretInText = []secretPattern{
	newSecretPattern(`(?i)`,
		`(?:password|passwd|pwd|passphrase|token|secret|api[_-]?key|access[_-]?key|private[_-]?key|client[_-]?secret|authorization|cookie|session[_-]?id)["']?\s*[:=]\s*["']?`,
		`([^\s"'&,;<>]{4,})`,
		[]string{"pass", "pwd", "token", "secret", "api", "access", "private", "client", "authorization", "cookie", "session"}, false, false),
	newSecretPattern(`(?i)`, `(?:bearer|basic)\s+`, `([A-Za-z0-9._~+/=-]{12,})`, []string{"bearer", "basic"}, true, false),
	newSecretPattern(``, ``,
		`((?:AKIA|ASIA)[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{30,}|xox[abpr]-[A-Za-z0-9-]{10,}|sk-[A-Za-z0-9_-]{20,})\b`,
		[]string{"AKIA", "ASIA", "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "xoxa-", "xoxb-", "xoxp-", "xoxr-", "sk-"}, true, false),
	newSecretPattern(``, ``,
		`(ya29\.[0-9A-Za-z_-]{20,}|eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*)`,
		[]string{"ya29.", "eyJ"}, true, false),
	newSecretPattern(``, ``, `(-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----)`, nil, false, true),
}

// blankSecrets replaces the secrets secretInText finds in s, keeping the names before them.
func blankSecrets(s string) string {
	for i := range secretInText {
		s = secretInText[i].blank(s)
	}
	return s
}

func (p *secretPattern) blank(s string) string {
	if p.plain || (p.fold && strings.ContainsAny(s, "Kſ")) {
		return p.whole.ReplaceAllString(s, "${1}(blanked)")
	}
	hay := s
	if p.fold {
		hay = asciiLower(s)
	}
	// next[k] is where starts[k] is next found at or after i: -1 nowhere, -2 not looked for yet.
	next := make([]int, len(p.starts))
	for k := range next {
		next[k] = -2
	}
	var b strings.Builder
	last, i := 0, 0
	for {
		pos := -1
		for k, st := range p.starts {
			if next[k] == -1 {
				continue
			}
			if next[k] < i {
				j := strings.Index(hay[i:], st)
				if j < 0 {
					next[k] = -1
					continue
				}
				next[k] = i + j
			}
			if pos < 0 || next[k] < pos {
				pos = next[k]
			}
		}
		if pos < 0 {
			break
		}
		i = pos + 1
		if p.word && pos > 0 && wordChar(s[pos-1]) {
			continue
		}
		m := p.at.FindStringSubmatchIndex(s[pos:])
		if m == nil {
			continue
		}
		b.WriteString(s[last:pos])
		b.WriteString(s[pos+m[2] : pos+m[3]])
		b.WriteString("(blanked)")
		last = pos + m[1]
		i = last
	}
	if last == 0 {
		return s
	}
	b.WriteString(s[last:])
	return b.String()
}

// asciiLower is s with its ASCII letters in lower case, byte for byte, so offsets stay.
func asciiLower(s string) string {
	b := []byte(s)
	for i, c := range b {
		if 'A' <= c && c <= 'Z' {
			b[i] = c + 'a' - 'A'
		}
	}
	return string(b)
}

// foldKey maps each letter of s to the same letter of its case-folding orbit (the one with the
// lowest code point: "K" for k, K and the Kelvin sign), as Go's (?i) matches them, so a name a
// case-insensitive regexp would find in s is a substring of foldKey(s), whatever its case.
func foldKey(s string) string {
	b := make([]byte, 0, len(s))
	for i := 0; i < len(s); {
		c := s[i]
		if c < utf8.RuneSelf {
			if 'a' <= c && c <= 'z' {
				c -= 'a' - 'A'
			}
			b = append(b, c)
			i++
			continue
		}
		r, n := utf8.DecodeRuneInString(s[i:])
		i += n
		least := r
		for f := unicode.SimpleFold(r); f != r; f = unicode.SimpleFold(f) {
			least = min(least, f)
		}
		b = utf8.AppendRune(b, least)
	}
	return string(b)
}

// secretCommands are commands that print a secret read from a secret store, whose output has
// no shape of its own (`az keyvault secret show --query value` printed a live value into a
// report, 2026-11-29).
var secretCommands = regexp.MustCompile(`(?i)\b(?:` + strings.Join([]string{
	`az\s+keyvault\s+(?:secret|key|certificate)\s+(?:show|download)`,
	`az\s+account\s+get-access-token`,
	`gcloud\s+secrets\s+versions\s+access`,
	`gcloud\s+auth\s+(?:application-default\s+)?print-(?:access|identity)-token`,
	`aws\s+secretsmanager\s+get-secret-value`,
	`aws\s+ssm\s+get-parameters?\b[^\n]*--with-decryption`,
	`security\s+find-(?:generic|internet)-password`,
	`op\s+(?:read|inject|item\s+get)`,
	`vault\s+(?:kv\s+get|read)`,
	`kubectl\s+get\s+secrets?`,
	`gh\s+auth\s+token`,
	`pass\s+show`,
	`bw\s+get`,
	`doppler\s+secrets\s+get`,
}, "|") + `)\b`)

// readsSecret says whether a command line reads a secret store.
func readsSecret(command string) bool { return secretCommands.MatchString(command) }

// secretCommandNote replaces the answer of a call that read a secret store.
const secretCommandNote = "(blanked: the output of a command that reads a secret)" //nolint:gosec // a note, not a credential

// blankSecretCommands replaces the text of each answer of a call whose arguments run a command
// that reads a secret store (FR-1448), and gives what such an answer printed, line by line, so
// it is blanked wherever else it is in the report, and the ids of those calls, so a machine's
// copy of their answers goes too.
func blankSecretCommands(calls []reports.Call) (secrets, callIDs []string) {
	for i := range calls {
		c := &calls[i]
		var args any
		if json.Unmarshal(c.Arguments, &args) != nil || !anyString(args, readsSecret) {
			continue
		}
		if c.CallID != "" {
			callIDs = append(callIDs, c.CallID)
		}
		var content []map[string]any
		if json.Unmarshal(c.Result, &content) != nil {
			c.Result = nil
			continue
		}
		for _, item := range content {
			text, ok := item["text"].(string)
			if !ok {
				continue
			}
			secrets = append(secrets, printedValues(text)...)
			item["text"] = secretCommandNote
		}
		c.Result, _ = json.Marshal(content)
	}
	return secrets, callIDs
}

// printedValues are what a command's output printed that looks like one value, 8 characters or
// more without a space: a line of its own, quotes taken off, or a JSON string after a name
// (`"value": "…"`, as `az keyvault secret show` prints it without --query; review 2026-11-29).
func printedValues(text string) []string {
	var out []string
	for line := range strings.SplitSeq(text, "\n") {
		v := strings.Trim(strings.TrimSpace(line), `"'`)
		if len(v) >= 8 && !strings.ContainsAny(v, " \t") {
			out = append(out, v)
		}
	}
	for _, m := range namedJSONString.FindAllStringSubmatch(text, -1) {
		out = append(out, m[1])
	}
	return out
}

// namedJSONString is a JSON string value after its name, 8 characters or more without a space.
var namedJSONString = regexp.MustCompile(`"[^"\n]*"\s*:\s*"([^"\s\\]{8,})"`)

// anyString says whether f holds for some string in v.
func anyString(v any, f func(string) bool) bool {
	switch x := v.(type) {
	case string:
		return f(x)
	case map[string]any:
		for _, vv := range x {
			if anyString(vv, f) {
				return true
			}
		}
	case []any:
		for _, vv := range x {
			if anyString(vv, f) {
				return true
			}
		}
	}
	return false
}
