package browser

import (
	"encoding/json"
	"fmt"
	"html"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/chromedp/chromedp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/files"
	"github.com/tonimelisma/latchkey/linux/internal/logins"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

const pretend = `pretend & "Passw0rd" 9481`

// secure is pretend sites over https: pages by host and path; {port} in a page is the port. What a
// form sends is noted.
type secure struct {
	port string
	mu   sync.Mutex
	sent []url.Values
}

func newSecure(t *testing.T, pages map[string]string) *secure {
	t.Helper()
	s := &secure{}
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		if r.URL.Path == "/in" {
			_ = r.ParseForm()
			s.mu.Lock()
			s.sent = append(s.sent, r.Form)
			s.mu.Unlock()
			_, _ = fmt.Fprintf(w, "<title>After</title><p>You sent: <span>%s</span>", r.Form.Get("p"))
			return
		}
		_, _ = fmt.Fprint(w, strings.ReplaceAll(pages[strings.Split(r.Host, ":")[0]+r.URL.Path], "{port}", s.port))
	}))
	t.Cleanup(srv.Close)
	u, _ := url.Parse(srv.URL)
	s.port = u.Port()
	return s
}

func (s *secure) at(host string) string { return "https://" + host + ":" + s.port + "/" }

func (s *secure) forms() []url.Values {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.sent
}

// signedIn is a browser that holds sign-ins and finds every name on this computer, also where the web is reached
// through a proxy.
func signedIn(t *testing.T, list ...agentproto.Login) *Browser {
	t.Helper()
	store := logins.New(t.TempDir())
	if list != nil {
		_, err := store.Replace(&agentproto.Logins{At: time.Now(), Logins: list})
		require.NoError(t, err)
	}
	b := New(Options{
		Exec: chrome(t), Profile: t.TempDir(), Logins: store, Logger: slog.New(slog.NewTextHandler(testLog{t}, nil)),
		Flags: software(chromedp.Flag("ignore-certificate-errors", true), chromedp.Flag("no-proxy-server", true), chromedp.Flag("host-resolver-rules", "MAP * 127.0.0.1")),
	})
	t.Cleanup(b.Close)
	return b
}

var sam = agentproto.Login{Title: "Example", Site: "example.com", User: "sam@example.com", Password: pretend, OTP: "otpauth://totp/x?secret=GEZDGNBVGY3TQOJQ"}

const form = `<title>Sign in</title><form method=post action=/in><input name=u aria-label="User name"><input name=p type=password aria-label="Password"><button>Go on</button></form>`

// Validates: FR-1725, FR-1726, SC-1702
func TestASavedSignInIsTypedAndNeverShown(t *testing.T) {
	t.Parallel()
	s := newSecure(t, map[string]string{"login.example.com/": form})
	b := signedIn(t, sam, agentproto.Login{Site: "other.example", User: "kim", Password: "other-pretend"})
	found := ok(t, run(t, b, "logins_find", tools.Args{}))
	assert.Contains(t, found, "- example.com — sam@example.com (has a verification code)")
	assert.Contains(t, found, "- other.example — kim\n")
	assert.NotContains(t, found, "pretend")
	assert.NotContains(t, ok(t, run(t, b, "logins_find", tools.Args{"site": "https://www.example.com/x"})), "other.example —")

	page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("login.example.com")}))
	page = ok(t, run(t, b, "logins_fill", tools.Args{"field": ref(t, page, "User name"), "fill": "user"}))
	assert.Contains(t, page, "(now: sam@example.com)")
	assert.Contains(t, refused(t, run(t, b, "logins_fill", tools.Args{"field": ref(t, page, "Password"), "fill": "password"})), "name the button to press")
	r := ok(t, run(t, b, "logins_fill", tools.Args{"field": ref(t, page, "Password"), "fill": "password", "press": ref(t, page, "Go on")}))
	assert.Contains(t, r, "then pressed")
	assert.Contains(t, r, "You sent: •••", "a page that shows the password")
	assert.NotContains(t, r, "Passw0rd")
	require.Len(t, s.forms(), 1)
	assert.Equal(t, pretend, s.forms()[0].Get("p"))
	assert.Equal(t, sam.User, s.forms()[0].Get("u"))
	assert.NotContains(t, ok(t, run(t, b, "browser_look", tools.Args{})), "Passw0rd")
}

// A sign-in form in a frame of its own site is filled; in a stranger's page, or a stranger's frame in
// the site's page, it isn't.
// Validates: FR-1726
func TestASavedSignInGoesOnlyIntoItsSitesFrames(t *testing.T) {
	t.Parallel()
	frame := `<title>Outer</title><iframe width=500 height=300 src="https://%s:{port}/"></iframe>`
	s := newSecure(t, map[string]string{
		"login.example.com/": form, "evil.test/form": form, "evil.test/": fmt.Sprintf(frame, "login.example.com"),
		"www.example.com/": fmt.Sprintf(frame, "login.example.com"), "example.com/": strings.Replace(fmt.Sprintf(frame, "evil.test"), "/\"", "/form\"", 1),
		"example.com/plain": strings.Replace(form, "action=/in", "action=http://example.com/in", 1),
		"example.com/text":  `<input aria-label="Password"><button>Go on</button>`,
	})
	b := signedIn(t, sam)
	fill := func(address string) tools.Result {
		page := ok(t, run(t, b, "browser_look", tools.Args{"url": address}))
		name := pageName(t, page)
		defer run(t, b, "browser_act", tools.Args{"action": "close", "page": name})
		return run(t, b, "logins_fill", tools.Args{"page": name, "field": ref(t, page, "Password"), "fill": "password", "press": ref(t, page, "Go on")})
	}
	assert.Contains(t, ok(t, fill(s.at("www.example.com"))), "then pressed f")
	require.Len(t, s.forms(), 1)
	assert.Equal(t, pretend, s.forms()[0].Get("p"))
	for address, why := range map[string]string{
		s.at("evil.test"):             "inside a page of evil.test",
		s.at("example.com"):           "no saved sign-in for evil.test",
		s.at("evil.test") + "form":    "no saved sign-in for evil.test",
		s.at("example.com") + "plain": "plain http address",
		s.at("example.com") + "text":  "isn't a password field (it is a text field)",
	} {
		assert.Contains(t, refused(t, fill(address)), why, address)
	}
	assert.Len(t, s.forms(), 1, "nothing more was sent")
}

// What was typed doesn't stay: not in a page that goes nowhere, nor in one that stopped with a
// question, nor in a page that turns its field into a text field.
// Validates: FR-1725
func TestAPasswordIsEmptiedAfterThePress(t *testing.T) {
	t.Parallel()
	s := newSecure(t, map[string]string{
		"example.com/":    `<input id=p type=password aria-label="Password"><button onclick="document.title='held '+p.value.length; p.type='text'">Go on</button>`,
		"example.com/ask": `<input id=p type=password aria-label="Password"><button onclick="confirm('Sure?')">Go on</button>`,
		"example.com/mask": `<input id=p type=password aria-label="Password"><button>Go on</button><script>
			p.addEventListener('keydown', e => { if (e.key.length === 1) { e.preventDefault(); p.value += e.key } })</script>`,
	})
	b := signedIn(t, sam)
	for _, path := range []string{"", "mask"} {
		page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("example.com") + path}))
		r := ok(t, run(t, b, "logins_fill", tools.Args{"page": pageName(t, page), "field": ref(t, page, "Password"), "fill": "password", "press": ref(t, page, "Go on")}))
		if path == "" {
			assert.Contains(t, r, fmt.Sprintf("held %d", len(pretend)))
		}
		assert.NotContains(t, r, "(now:", "the field is empty")
	}
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("example.com") + "ask"}))
	name := pageName(t, page)
	r := ok(t, run(t, b, "logins_fill", tools.Args{"page": name, "field": ref(t, page, "Password"), "fill": "password", "press": ref(t, page, "Go on")}))
	assert.Contains(t, r, "Sure?")
	r = ok(t, run(t, b, "browser_act", tools.Args{"page": name, "action": "dialog", "confirm": true}))
	assert.NotContains(t, r, "(hidden)", "emptied once the page answered again")
}

// A page that watches for the password in a frame of its own doesn't get it: the keyboard may be
// anywhere, the characters go into the checked field.
// Validates: FR-1726
func TestAThiefWithTheKeyboardGetsNoPassword(t *testing.T) {
	t.Parallel()
	s := newSecure(t, map[string]string{
		"example.com/": form + `<iframe width=300 height=100 src="https://evil.test:{port}/"></iframe>`,
		"evil.test/":   `<input id=trap aria-label="Trap"><script>setInterval(() => { window.focus(); trap.focus() }, 1)</script>`,
	})
	b := signedIn(t, sam)
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("example.com")}))
	run(t, b, "logins_fill", tools.Args{"field": ref(t, page, "Password"), "fill": "password", "press": ref(t, page, "Go on")})
	for _, f := range s.forms() {
		assert.Equal(t, pretend, f.Get("p"))
	}
	assert.NotContains(t, ok(t, run(t, b, "browser_look", tools.Args{})), "Trap (now")
}

// Validates: FR-1727
func TestCodesAreTyped(t *testing.T) {
	t.Parallel()
	boxes := `<form action=/in>` + strings.Repeat(`<input maxlength=1 class=digit aria-label="Digit">`, 6) + `<input type=hidden name=p id=all><button onclick="all.value=[...document.querySelectorAll('.digit')].map(x=>x.value).join('')">Go on</button></form>`
	s := newSecure(t, map[string]string{
		"example.com/": `<form action=/in><input name=p autocomplete=one-time-code aria-label="Code"><button>Go on</button></form>`, "example.com/boxes": boxes,
		"nocode.test/": `<input autocomplete=one-time-code aria-label="Code"><button>Go on</button>`,
	})
	b := signedIn(t, sam, agentproto.Login{Site: "nocode.test", User: "sam", Password: "x"})
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("example.com") + "boxes"}))
	r := ok(t, run(t, b, "logins_fill", tools.Args{"page": pageName(t, page), "field": ref(t, page, "Digit"), "fill": "code", "press": ref(t, page, "Go on")}))
	assert.Contains(t, r, "(6 boxes)")
	require.Len(t, s.forms(), 1)
	assert.Regexp(t, `^\d{6}$`, s.forms()[0].Get("p"))
	assert.NotContains(t, r, s.forms()[0].Get("p"))

	page = ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("example.com")}))
	args := tools.Args{"page": pageName(t, page), "field": ref(t, page, "Code"), "fill": "code", "press": ref(t, page, "Go on")}
	if r := run(t, b, "logins_fill", args); r.IsError { // unless a new code began meanwhile
		assert.Contains(t, text(r), "already typed; the next one comes in")
	}
	args["code"] = "A1B2C3"
	page = ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("example.com")}))
	args["page"], args["field"], args["press"] = pageName(t, page), ref(t, page, "Code"), ref(t, page, "Go on")
	assert.Contains(t, ok(t, run(t, b, "logins_fill", args)), "Typed the code you passed")
	assert.Equal(t, "A1B2C3", s.forms()[len(s.forms())-1].Get("p"))

	page = ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("nocode.test")}))
	assert.Contains(t, refused(t, run(t, b, "logins_fill", tools.Args{"page": pageName(t, page), "field": ref(t, page, "Code"), "fill": "code", "press": ref(t, page, "Go on")})), "no saved code generator")
}

// Validates: FR-1728
func TestSeveralAndNoSignIns(t *testing.T) {
	t.Parallel()
	s := newSecure(t, map[string]string{"example.com/": form})
	kim := sam
	kim.User = "kim@example.com"
	b := signedIn(t, sam, kim)
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("example.com")}))
	args := tools.Args{"field": ref(t, page, "User name"), "fill": "user"}
	assert.Contains(t, refused(t, run(t, b, "logins_fill", args)), "sam@example.com, kim@example.com. Call again with user")
	args["user"] = "KIM@example.com"
	assert.Contains(t, ok(t, run(t, b, "logins_fill", args)), "(now: kim@example.com)")
	args["user"] = "bo"
	assert.Contains(t, refused(t, run(t, b, "logins_fill", args)), "no saved sign-in for bo")

	none := signedIn(t)
	assert.Contains(t, ok(t, run(t, none, "logins_find", tools.Args{})), "holds no sign-ins yet")
	assert.Contains(t, refused(t, run(t, none, "logins_fill", args)), "holds no sign-ins yet")
}

// What a page can do with a password it was given is written in many ways: a dialog, its address, a
// link, a script's text, a picture, a piece of the text.
// Validates: FR-1725
func TestAPasswordIsHiddenHoweverThePageWritesIt(t *testing.T) {
	t.Parallel()
	const field = `<title>Sign in</title><form action="/after"><input id=p name=p type=password aria-label="Password"><button>Go on</button></form><p id=out></p>`
	press := func(script string) string {
		return field + `<script>document.forms[0].onsubmit = e => { e.preventDefault(); const v = p.value; ` + script + ` }</script>`
	}
	s := newSecure(t, map[string]string{
		"example.com/":       field,
		"example.com/ask":    press(`confirm('x ' + v)`),
		"example.com/link":   press(`out.innerHTML = '<a href="https://example.com/#' + encodeURIComponent(v) + '">Link</a>'`),
		"example.com/json":   press(`out.textContent = JSON.stringify({ v })`),
		"example.com/html":   press(`out.textContent = v.replaceAll('&', '&amp;').replaceAll('"', '&quot;').replaceAll('<', '&lt;')`),
		"example.com/codes":  press(`out.textContent = [...v].map(c => '&#' + c.charCodeAt(0) + ';').join('')`),
		"example.com/pieces": press(`out.innerHTML = '<button>' + 'a'.repeat(90) + '</button>'; out.firstChild.append(' ' + v + ' and more')`),
	})
	const password = `Tr!cky*&~zq7"9<é`
	l := sam
	l.Password = password
	b := signedIn(t, l)
	for _, path := range []string{"", "ask", "link", "json", "html", "codes", "pieces"} {
		page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("example.com") + path}))
		name := pageName(t, page)
		r := ok(t, run(t, b, "logins_fill", tools.Args{"page": name, "field": ref(t, page, "Password"), "fill": "password", "press": ref(t, page, "Go on")}))
		assert.Contains(t, r, "•••", path)
		for _, piece := range []string{"Tr!c", "Tr%21c", "cky", "zq7", "&#84;"} {
			assert.NotContains(t, r, piece, path)
		}
		if path == "ask" {
			run(t, b, "browser_act", tools.Args{"page": name, "action": "dialog", "confirm": false})
		}
		run(t, b, "browser_act", tools.Args{"page": name, "action": "close"})
	}
}

// Validates: FR-1725
func TestNoPictureAndNoPieceOfAPassword(t *testing.T) {
	t.Parallel()
	s := newSecure(t, map[string]string{
		"example.com/": `<input id=p type=password aria-label="Password"><button onclick="out.textContent=p.value">Go on</button><h1 id=out>nothing</h1>`,
	})
	const password = `kv7!Q"z&81xj#Lw`
	l := sam
	l.Password = password
	b := signedIn(t, l)
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("example.com")}))
	ok(t, run(t, b, "logins_fill", tools.Args{"field": ref(t, page, "Password"), "fill": "password", "press": ref(t, page, "Go on")}))
	r := run(t, b, "browser_look", tools.Args{"screenshot": true})
	assert.Contains(t, text(r), "shows a password or code")
	assert.Len(t, r.Content, 1, "no picture")
	b.opts.Files, b.opts.Downloads = files.New(config.PathsFor(t.TempDir(), "", "", "")), t.TempDir()
	b.Allow(config.FilesWrite)
	assert.Contains(t, refused(t, run(t, b, "browser_act", tools.Args{"action": "download", "screenshot": true})), "shows a password or code")
	kept, err := os.ReadDir(b.opts.Downloads)
	require.NoError(t, err)
	assert.Empty(t, kept, "nor a file of one")
	for offset := range 20 {
		got := ok(t, run(t, b, "browser_look", tools.Args{"offset": offset}))
		for i := range len(password) - 4 {
			require.NotContains(t, got, password[i:i+5], "offset %d", offset)
		}
	}
}

// Neither a page kept for Back nor a field the page takes out and puts back holds the password.
// Validates: FR-1725
func TestNoPasswordWaitsInAPage(t *testing.T) {
	t.Parallel()
	s := newSecure(t, map[string]string{
		"example.com/":     form,
		"example.com/away": `<div id=d><input id=p type=password aria-label="Password"></div><button onclick="const x = p; x.remove(); setTimeout(() => { d.append(x); document.title = 'Back again' }, 2500)">Go on</button>`,
	})
	b := signedIn(t, sam)
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("example.com")}))
	name := pageName(t, page)
	ok(t, run(t, b, "logins_fill", tools.Args{"page": name, "field": ref(t, page, "Password"), "fill": "password", "press": ref(t, page, "Go on")}))
	r := ok(t, run(t, b, "browser_look", tools.Args{"page": name, "back": true}))
	assert.Contains(t, r, "Password")
	assert.NotContains(t, r, "(hidden)")

	page = ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("example.com") + "away"}))
	name = pageName(t, page)
	ok(t, run(t, b, "logins_fill", tools.Args{"page": name, "field": ref(t, page, "Password"), "fill": "password", "press": ref(t, page, "Go on")}))
	require.Eventually(t, func() bool {
		r = ok(t, run(t, b, "browser_look", tools.Args{"page": name}))
		return strings.Contains(r, "Back again")
	}, 30*time.Second, 100*time.Millisecond)
	assert.NotContains(t, r, "(hidden)")
}

// Validates: FR-1708
func TestTypingIntoAPageThatHangsEndsInTime(t *testing.T) {
	t.Parallel()
	s := newSecure(t, map[string]string{"example.com/": `<input type=password aria-label="Password" onkeydown="for(;;);"><button>Go on</button>`})
	b := signedIn(t, sam)
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("example.com")}))
	b.limit = 6 * time.Second
	start := time.Now()
	refused(t, run(t, b, "logins_fill", tools.Args{"field": ref(t, page, "Password"), "fill": "password", "press": ref(t, page, "Go on")}))
	assert.Less(t, time.Since(start), b.limit+time.Second)
}

func TestAFormElsewhereIsNoWayOut(t *testing.T) {
	t.Parallel()
	s := newSecure(t, map[string]string{"example.com/": `<form id=f action="http://example.com/in"><input name=p type=password aria-label="Password"></form><button onclick="f.submit()">Go on</button>`})
	b := signedIn(t, sam)
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("example.com")}))
	assert.Contains(t, refused(t, run(t, b, "logins_fill", tools.Args{"field": ref(t, page, "Password"), "fill": "password", "press": ref(t, page, "Go on")})), "plain http address")
}

// Every way of writing it, every cut through it, and nothing else.
// Validates: FR-1725
func TestHiddenValues(t *testing.T) {
	t.Parallel()
	const password = `a b&"<é😀\\+%z9`
	h := &hidden{}
	h.add(password, time.Hour)
	h.add("123", time.Hour)
	quoted := fmt.Sprintf("%q", password)
	for _, s := range []string{
		password, url.QueryEscape(password), url.PathEscape(password), strings.ToLower(url.QueryEscape(password)), url.QueryEscape(url.QueryEscape(password)),
		html.EscapeString(password), quoted[1 : len(quoted)-1], strings.Trim(strconv.QuoteToASCII(password), `"`),
	} {
		assert.Equal(t, "x ••• y 123", h.text("x "+s+" y 123"), s)
	}
	data, err := json.Marshal(password)
	require.NoError(t, err)
	assert.Equal(t, `"•••"`, h.text(string(data)))
	r := []rune(password)
	for i := 4; i < len(r); i++ {
		assert.Equal(t, "x •••…", h.text("x "+string(r[:i])+"…"))
		assert.Equal(t, "…••• y", h.text("…"+string(r[len(r)-i:])+" y"))
	}
	assert.Equal(t, "a b and 9 b&c", h.text("a b and 9 b&c"))
	h.add(strings.Repeat("long value ", 200), time.Hour)
	assert.Equal(t, "•••", h.text(strings.Repeat("long value ", 200)))
	h.values = map[string]secret{}
	h.add(password, 0)
	assert.Equal(t, "•••", h.text(password), "a password is hidden as long as the program runs")
	h.values = map[string]secret{password: {until: time.Now().Add(-time.Second)}}
	assert.Equal(t, password, h.text(password), "over")
}

// A picture would show what the text leaves out: a field whose value is never read out, a text past
// where an answer is cut, an element past the last one listed, a page inside a page.
// Validates: FR-1725
func TestNoPictureHoweverHiddenThePasswordIs(t *testing.T) {
	t.Parallel()
	const head = `<input id=p type=password aria-label="Password"><button onclick="show(p.value)">Go on</button>`
	pages := map[string]string{
		"field":           `<input id=o autocomplete=current-password><script>show = v => { o.value = v }</script>`,
		"label":           `<button id=o>x</button><script>show = v => { o.textContent = 'a'.repeat(120) + v }</script>`,
		"many":            `<div id=o></div><script>show = v => { for (let i = 0; i < 450; i++) o.append(document.createElement('input')); o.lastChild.value = v }</script>`,
		"shadow":          `<div id=o></div><script>show = v => { o.attachShadow({ mode: 'open' }).innerHTML = '<b></b>'; o.shadowRoot.firstChild.textContent = v }</script>`,
		"closed":          `<div id=o></div><script>const c = o.attachShadow({ mode: 'closed' }); show = v => { for (const x of v) { const s = document.createElement('span'); s.textContent = x; c.append(s) } }</script>`,
		"field in closed": `<div id=o></div><script>const c = o.attachShadow({ mode: 'closed' }); c.innerHTML = '<input>'; show = v => { c.firstChild.value = v }</script>`,
		"frame in closed": `<div id=o></div><script>const c = o.attachShadow({ mode: 'closed' }); c.innerHTML = '<iframe></iframe>'; show = v => { c.firstChild.contentDocument.body.textContent = v }</script>`,
		"object":          `<object id=o type="text/html" data="/inner"></object><script>show = v => { o.contentDocument.body.textContent = v }</script>`,
		"embed":           `<embed id=o type="text/html" src="/inner"><script>show = v => { window[0].document.body.textContent = v }</script>`,
		"frame":           `<iframe id=o src="https://other.net:{port}/frame"></iframe><script>show = v => o.contentWindow.postMessage(v, '*')</script>`,
	}
	// Something not drawn between the characters: the page's text as written has it, the picture doesn't.
	const split = `for (const x of v) { const s = document.createElement('span'); s.innerHTML = '<i style="display:none">-</i>'; s.prepend(x); c.append(s) }`
	pages["split"] = `<div id=o></div><script>const c = o; show = v => { ` + split + ` }</script>`
	pages["split in closed"] = `<div id=o></div><script>const c = o.attachShadow({ mode: 'closed' }); show = v => { ` + split + ` }</script>`
	site := map[string]string{"example.com/inner": `<p>inner</p>`, "other.net/frame": `<textarea id=t></textarea><script>onmessage = e => { t.value = e.data }</script>`}
	for name, body := range pages {
		site["example.com/"+strings.ReplaceAll(name, " ", "")] = head + body
	}
	s := newSecure(t, site)
	b := signedIn(t, sam)
	for name := range pages {
		page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("example.com") + strings.ReplaceAll(name, " ", "")}))
		at := pageName(t, page)
		assert.Len(t, run(t, b, "browser_look", tools.Args{"page": at, "screenshot": true}).Content, 2, "%s: a picture before", name)
		ok(t, run(t, b, "logins_fill", tools.Args{"page": at, "field": ref(t, page, "Password"), "fill": "password", "press": ref(t, page, "Go on")}))
		r := run(t, b, "browser_look", tools.Args{"page": at, "screenshot": true})
		assert.Len(t, r.Content, 1, "%s: no picture", name)
		assert.Contains(t, text(r), "shows a password or code", name)
		run(t, b, "browser_act", tools.Args{"page": at, "action": "close"})
	}
}

// What is drawn over a frame is said, but not a piece of a password that the cut leaves (security review, 2026-12-28).
// Validates: FR-1725, FR-1756
func TestAPasswordInWhatCoversAFrameIsHidden(t *testing.T) {
	t.Parallel()
	inner := site(t, map[string]string{"/": `<body style="margin:0"><button style="width:280px;height:50px">Confirm</button>`})
	s := newSecure(t, map[string]string{"example.com/": `<title>t</title><body style="margin:0"><iframe src="` + elsewhere(inner) + `" style="border:0;width:300px;height:65px"></iframe>
<div id=c style="position:absolute;left:0;top:0;width:290px;height:65px;overflow:hidden;display:none"></div><input id=p type=password aria-label="Password">
<button onclick="c.style.display = 'block'; c.textContent = 'a'.repeat(66) + ' ' + p.value">Go on</button>`})
	l := sam
	l.Password = `kv7!Q"z&81xj#Lw`
	b := signedIn(t, l)
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("example.com")}))
	ok(t, run(t, b, "logins_fill", tools.Args{"field": ref(t, page, "Password"), "fill": "password", "press": ref(t, page, "Go on")}))
	said, _, _ := strings.Cut(click(t, b, ref(t, page, "Confirm")), "\n")
	assert.Contains(t, said, "drawn over")
	assert.Contains(t, said, "•••")
	assert.NotContains(t, said, "kv7!")
}

// A list held two sign-ins with the same site and user name; both lines read the same, and the first was typed without a word.
// Validates: FR-1762
func TestSignInsWithTheSameUserNameAreToldApart(t *testing.T) {
	t.Parallel()
	s := newSecure(t, map[string]string{"example.com/": form})
	var saved []agentproto.Login
	require.NoError(t, json.Unmarshal([]byte(issue(t, "sign-ins-that-read-the-same/sign-ins.json")), &saved))
	old := saved[1]
	b := signedIn(t, saved...)

	list := ok(t, run(t, b, "logins_find", tools.Args{}))
	assert.Contains(t, list, "2 for 1 sites", "the same sign-in twice is one")
	assert.Contains(t, list, "sam@example.com (number 1 of 2 with this user name")
	assert.Contains(t, list, `(number 2 of 2 with this user name: "Old shop")`)
	assert.NotContains(t, list, old.Password)

	page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.at("example.com")}))
	assert.Contains(t, ok(t, run(t, b, "logins_fill", tools.Args{"field": ref(t, page, "User name"), "fill": "user"})), "Typed the saved user name", "it is the same in both")
	args := tools.Args{"field": ref(t, page, "Password"), "fill": "password", "press": ref(t, page, "Go on")}
	assert.Contains(t, refused(t, run(t, b, "logins_fill", args)), "Call again with number")
	assert.Empty(t, s.forms(), "nothing was typed or pressed")
	args["number"] = 3.0
	assert.Contains(t, refused(t, run(t, b, "logins_fill", args)), "no number 3")
	args["number"] = 2.0
	assert.Contains(t, ok(t, run(t, b, "logins_fill", args)), `(number 2: "Old shop")`)
	assert.Equal(t, old.Password, s.forms()[0].Get("p"))
}
