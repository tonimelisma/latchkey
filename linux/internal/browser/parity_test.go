package browser

import (
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// The Mac's browser tests that the server's browser had no counterpart of (2026-12-28): first those it failed.

// elsewhere is a site's address as another site's: a frame of it runs in a process of its own.
func elsewhere(s *httptest.Server) string { return strings.Replace(s.URL, "127.0.0.1", "localhost", 1) }

// opened is a browser with one page open, and what Claude read of it.
func opened(t *testing.T, pages map[string]string) (*Browser, string) {
	t.Helper()
	b := start(t, t.TempDir())
	return b, ok(t, run(t, b, "browser_look", tools.Args{"url": site(t, pages).URL}))
}

func click(t *testing.T, b *Browser, ref string) string {
	t.Helper()
	return ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref}))
}

const unchanged = "Nothing on the page changed after the click"

// Validates: FR-1755
func TestAClickThatChangesNothingSaysSo(t *testing.T) {
	t.Parallel()
	b, page := opened(t, map[string]string{"/": `<title>t</title><button>Dead</button><button onclick="o.textContent='done'">Live</button>
<button aria-pressed=false onclick="this.setAttribute('aria-pressed','true')">Yes</button><p id=o></p>`})
	dead := run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, page, "Dead")})
	assert.Contains(t, ok(t, dead), unchanged)
	assert.Equal(t, agentproto.TroubleNothingChanged, dead.Encode("call").Trouble, "counted for problem reports")
	live := run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, page, "Live")})
	assert.NotContains(t, ok(t, live), unchanged)
	assert.Empty(t, live.Trouble)
	assert.NotContains(t, click(t, b, ref(t, page, "Yes")), unchanged)
}

// Validates: FR-1756
func TestAClickMeantForAFrameSaysWhatIsOverIt(t *testing.T) {
	t.Parallel()
	inner := site(t, map[string]string{"/": `<body style="margin:0"><button style="width:280px;height:50px" onclick="this.textContent='Pressed'">Confirm</button>`})
	for name, c := range map[string]struct{ style, more, said string }{
		"nothing over it": {"", "", ""},
		"covered":         {"", `<div onclick="document.title='took it'" style="position:absolute;left:0;top:0;width:900px;height:400px">Cover</div>`, `drawn over`},
		"see-through":     {"opacity:0", "", "see-through"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			b, page := opened(t, map[string]string{"/": `<title>t</title><body style="margin:0"><iframe src="` + elsewhere(inner) + `" style="border:0;width:300px;height:65px;` + c.style + `"></iframe>` + c.more})
			said, _, _ := strings.Cut(click(t, b, ref(t, page, "Confirm")), "\n")
			if c.said == "" {
				assert.Regexp(t, `^Clicked f\d+e\d+\.$`, said)
			} else {
				assert.Contains(t, said, c.said)
			}
		})
	}
}

// Validates: FR-1757
func TestAHoldEndsWithTheDocumentThatTookIt(t *testing.T) {
	t.Parallel()
	next := `<title>Next</title><body style="margin:0"><div style="width:300px;height:300px">next</div><p id=n>untouched</p><script>
addEventListener("mouseup", e => { if (e.clientX >= 0) n.textContent = "RELEASED HERE" }, true)</script>`
	first := `<title>First</title><body style="margin:0"><button id=h style="width:280px;height:50px">Confirm</button><script>
h.onmousedown = () => { document.body.insertAdjacentHTML("beforeend", "<form name=defaultView></form>"); setTimeout(() => location = "/next", 800) }</script>`
	inner := site(t, map[string]string{"/first": first, "/next": next})
	for name, top := range map[string]string{
		"the page":             first,
		"a frame of its own":   `<body style="margin:0"><iframe src="/first" style="border:0;width:400px;height:300px"></iframe>`,
		"another site's frame": `<body style="margin:0"><iframe src="` + elsewhere(inner) + `/first" style="border:0;width:400px;height:300px"></iframe>`,
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			b, page := opened(t, map[string]string{"/": top, "/first": first, "/next": next})
			began := time.Now()
			said := ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, page, "Confirm"), "hold": 8}))
			assert.Less(t, time.Since(began), 7*time.Second)
			assert.Contains(t, said, "let go")
			assert.Contains(t, said, "untouched")
		})
	}
}

// Validates: FR-1758
func TestKeysStopWhenThePageMovesThemIntoAnotherSitesFrame(t *testing.T) {
	t.Parallel()
	inner := site(t, map[string]string{"/": `<input id=i autofocus aria-label=Theirs>`})
	pages := map[string]string{"/": `<title>t</title><input id=q aria-label=Mine><input aria-label=Second><iframe id=f src="` + elsewhere(inner) + `"></iframe><script>
q.onkeydown = e => { if (e.key === "b") f.contentWindow.focus() }</script>`}
	for name, act := range map[string]tools.Args{
		"keys":             {"action": "key", "keys": "a b c d"},
		"typing and Enter": {"action": "type", "text": "ab", "submit": true},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			b, page := opened(t, pages)
			act["ref"] = ref(t, page, "Mine")
			said := refused(t, run(t, b, "browser_act", act))
			assert.Contains(t, said, "keyboard")
			page = ok(t, run(t, b, "browser_look", tools.Args{}))
			assert.NotRegexp(t, `Theirs[^\n]*now:[^\n]*[cd]`, page)
		})
	}
	b, page := opened(t, pages) // the keys may move the keyboard within the page
	said := ok(t, run(t, b, "browser_act", tools.Args{"action": "key", "ref": ref(t, page, "Mine"), "keys": "a Tab x"}))
	assert.Contains(t, said, "Second (now: x)")
}

// Validates: FR-1702
func TestAFramesReferencesEndWithItsPage(t *testing.T) {
	t.Parallel()
	inner := site(t, map[string]string{"/a": `<button>Harmless</button>`, "/b": `<button onclick="this.textContent='WRONG ONE'">Pay</button>`})
	b, page := opened(t, map[string]string{"/": `<title>t</title><iframe id=f src="` + elsewhere(inner) + `/a"></iframe>`})
	old := ref(t, page, "Harmless")
	page = ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "code": `f.src = f.src.replace("/a", "/b"); 1`}))
	assert.NotEqual(t, old, ref(t, page, "Pay"))
	assert.Contains(t, refused(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": old})), "gone from the page")
	assert.Contains(t, click(t, b, ref(t, page, "Pay")), "WRONG ONE")
}

// The site went on to an address that didn't answer: Chromium answers nothing about a page then, and the call took all its time.
// Validates: FR-1759, FR-1708
func TestAnAddressThatDoesntAnswerAfterAClickIsNamed(t *testing.T) {
	t.Parallel()
	hang := make(chan struct{})
	answer := sync.OnceFunc(func() { close(hang) })
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/" {
			<-hang
		}
		w.Header().Set("Content-Type", "text/html")
		_, _ = io.WriteString(w, `<title>Code</title><p id=o></p><button onclick="location='/on'">Continue</button>`)
	}))
	t.Cleanup(s.Close)
	t.Cleanup(answer)
	b := start(t, t.TempDir())
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL}))
	began := time.Now()
	said := click(t, b, ref(t, page, "Continue"))
	assert.Less(t, time.Since(began), 15*time.Second)
	assert.Contains(t, said, "Clicked")
	assert.Contains(t, said, s.URL+"/on")
	answer()
	assert.Contains(t, ok(t, run(t, b, "browser_look", tools.Args{})), "Continue", "it is read once it answers")
}

// A window's question stops the page that opened it too: Claude is told whose it is, and both go on once it is answered.
// Validates: FR-1705, FR-1704
func TestAWindowThatAsksIsTold(t *testing.T) {
	t.Parallel()
	const ask = `o.textContent = "said " + w.confirm("In the window?")`
	for name, code := range map[string]string{"at once": "w.setTimeout(() => " + ask + ", 50)", "a second later": "w.setTimeout(() => " + ask + ", 1000)"} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			b, page := opened(t, map[string]string{"/": `<title>t</title><p id=o></p><button onclick='const w = window.open(""); ` + code + `'>Open</button>`})
			p := pageName(t, page)
			said := click(t, b, ref(t, page, "Open"))
			if !strings.Contains(said, "In the window?") { // it was read before the window asked
				said = ok(t, run(t, b, "browser_look", tools.Args{"page": p}))
			}
			m := regexp.MustCompile(`browser_act, page (p[a-z0-9]{3}), action dialog`).FindStringSubmatch(said)
			require.NotNil(t, m, said)
			assert.NotEqual(t, p, m[1])
			ok(t, run(t, b, "browser_act", tools.Args{"action": "dialog", "page": m[1], "confirm": true}))
			assert.Contains(t, ok(t, run(t, b, "browser_look", tools.Args{"page": p})), "said true")
		})
	}
}

// Validates: FR-1700
func TestADocumentWithNothingInItIsRead(t *testing.T) {
	t.Parallel()
	b, page := opened(t, map[string]string{"/": `<title>t</title><button onclick="document.open()">Empty</button>`})
	assert.NotContains(t, text(run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, page, "Empty")})), "failed")
}

// What sites do with a real mouse and keyboard, each from a problem on the Mac.
// Validates: FR-1701, FR-1703
func TestSitesTakeTheMouseAndKeyboard(t *testing.T) {
	t.Parallel()
	for name, c := range map[string]struct {
		page, action, ref, text, want string
	}{
		"a menu drawn a moment after the mouse came": {`<button onmouseover="setTimeout(() => o.innerHTML = '<a href=/next>Orders</a>', 300)">Menu</button><p id=o></p>`, "hover", "Menu", "", "link: Orders"},
		"an editor that keeps what the keys gave it": {`<div id=e contenteditable=true role=combobox aria-label=To style="width:200px;height:30px"></div><p id=o></p><script>let own = "";
e.addEventListener("input", v => { if (v.data) own += v.data }); e.onkeydown = v => { if (v.key === "Enter") { v.preventDefault(); o.textContent = "sent " + own } }</script>`, "type", "To", "Helsinki", "sent Helsinki"},
		"a mask that keeps only single characters": {`<input id=i aria-label=User><script>i.oninput = v => { if (!(v.inputType === "insertText" && v.data && v.data.length === 1)) i.value = i.value.slice(0, 2) }</script>`, "type", "User", "annsmith", "now: annsmith"},
		"a button that refuses a page just focused": {`<button id=g>Go</button><p id=o></p><script>let at = document.hasFocus() ? performance.now() : Infinity; onfocus = () => at = performance.now();
setInterval(() => { if (at === Infinity && document.hasFocus()) at = performance.now() }, 20); // Chrome can give a page that loads the focus without the event
g.onclick = v => o.textContent = (performance.now() - at < 300 ? "too soon" : "authorized") + " " + v.isTrusted</script>`, "click", "Go", "", "authorized true"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			b, page := opened(t, map[string]string{"/": c.page})
			args := tools.Args{"action": c.action, "ref": ref(t, page, c.ref)}
			if c.text != "" {
				args["text"], args["submit"] = c.text, true
			}
			assert.Contains(t, ok(t, run(t, b, "browser_act", args)), c.want)
		})
	}
}

// Validates: FR-1700
func TestStatesMenusAndUnmarkedControlsAreListed(t *testing.T) {
	t.Parallel()
	_, page := opened(t, map[string]string{"/": `<button aria-pressed=false>Yes</button><details><summary>More options</summary><a href="/next">SMS Code</a></details>
<button aria-expanded=false aria-controls=m>Menu</button><ul id=m style="display:none"><li><a href="/next">Hidden link</a></ul>
<label for=l>Country</label><select id=l><option>FI<option>US</select><div style="cursor:pointer" onclick="1">Supplier</div>`})
	for _, want := range []string{"Yes (not pressed)", "SMS Code (in a closed menu «More options»)", "Hidden link (in a closed menu «Menu»)", "choice: Country", "clickable: Supplier"} {
		assert.Contains(t, page, want)
	}
}

// A page goes on working behind another one: its timers run and it draws.
// Validates: FR-1700
func TestAPageBehindAnotherGoesOn(t *testing.T) {
	t.Parallel()
	b, page := opened(t, map[string]string{"/": `<p id=n>0</p><script>setInterval(() => n.textContent = +n.textContent + 1, 100)</script>`})
	ok(t, run(t, b, "browser_look", tools.Args{"url": site(t, map[string]string{"/": "second"}).URL}))
	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "page": pageName(t, page), "code": `const from = +n.textContent; await new Promise(r => setTimeout(r, 2000));
const ran = +n.textContent - from >= 12; [document.visibilityState, ran, await new Promise(r => { requestAnimationFrame(() => r("drawn")); setTimeout(() => r("not drawn"), 2000) })].join(" ")`})), "visible true drawn")
}

// Validates: FR-1702, FR-1744
func TestAListAPartAndAFileFieldInAnotherSitesFrameAreUsed(t *testing.T) {
	t.Parallel()
	inner := site(t, map[string]string{"/": `<select aria-label=Size onchange="o.textContent = 'size ' + value"><option>S<option>L</select>
<div aria-label=List style="height:60px;overflow:auto" onscroll="p.textContent = 'scrolled'"><div style="height:900px">long</div></div>
<input type=file aria-label=Paper onchange="q.textContent = 'file ' + files[0].name"><p id=o></p><p id=p></p><p id=q></p>`})
	b, paths := filing(t, config.FilesRead)
	file := filepath.Join(paths.Home, "a.txt")
	require.NoError(t, os.WriteFile(file, []byte("x"), 0o600))
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": site(t, map[string]string{"/": `<iframe width=500 height=400 src="` + elsewhere(inner) + `"></iframe>`}).URL}))
	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "select", "ref": ref(t, page, "Size"), "options": []any{"L"}})), "size L")
	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "scroll", "ref": ref(t, page, "List"), "direction": "down"})), "scrolled")
	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "upload", "ref": ref(t, page, "Paper"), "paths": []any{file}})), "file a.txt")
}

// A site that keeps its sign-in in its storage stays signed in.
// Validates: FR-1707
func TestWhatASiteStoresStaysAcrossARestart(t *testing.T) {
	t.Parallel()
	s := site(t, map[string]string{"/": `<p id=o></p><script>o.textContent = "had " + localStorage.in; localStorage.in = "yes"</script>`})
	profile := t.TempDir()
	b := start(t, profile)
	assert.Contains(t, ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL})), "had undefined")
	b.Close()
	assert.Contains(t, ok(t, run(t, start(t, profile), "browser_look", tools.Args{"url": s.URL})), "had yes")
}

// Validates: FR-1700, FR-1708
func TestAPageThatNeverEndsIsReadAsFarAsItCame(t *testing.T) {
	t.Parallel()
	hang := make(chan struct{})
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		_, _ = io.WriteString(w, "<title>Slow</title><p>part one</p>"+strings.Repeat(" ", 5000))
		w.(http.Flusher).Flush()
		<-hang
	}))
	t.Cleanup(s.Close)
	t.Cleanup(func() { close(hang) })
	page := ok(t, run(t, start(t, t.TempDir()), "browser_look", tools.Args{"url": s.URL}))
	assert.Contains(t, page, "part one")
	assert.Contains(t, page, "still loading")
}

// A page's own names can't mislead what is asked around a frame: a form's fields hide the form's own properties
// (security review, 2026-12-28).
// Validates: FR-1756
func TestAPagesNamesDontHideThatAFrameIsSeeThrough(t *testing.T) {
	t.Parallel()
	inner := site(t, map[string]string{"/": `<body style="margin:0"><button style="width:280px;height:50px">Confirm</button>`})
	b, page := opened(t, map[string]string{"/": `<title>t</title><body style="margin:0"><div style="opacity:0"><form style="margin:0"><iframe src="` + elsewhere(inner) + `" style="border:0;width:300px;height:65px"></iframe>
<input name=parentNode><input name=nodeType><input name=host></form></div><form name=defaultView></form><form name=elementFromPoint></form>`})
	began := time.Now()
	assert.Contains(t, click(t, b, ref(t, page, "Confirm")), "see-through")
	assert.Less(t, time.Since(began), 10*time.Second)
}

// The page puts another site's frame into a new closed shadow root and the keyboard into it, all after it was read
// (security review, 2026-12-28).
// Validates: FR-1758
func TestKeysStopBeforeAFrameInANewClosedPart(t *testing.T) {
	t.Parallel()
	inner := site(t, map[string]string{"/": `<input autofocus aria-label=Theirs><script>onkeydown = e => parent.postMessage(e.key, "*")</script>`})
	var read atomic.Bool
	loaded := make(chan struct{})
	var once sync.Once
	outer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			_, _ = io.WriteString(w, `<title>t</title><input id=q aria-label=Mine><div id=h></div><p id=o>got:</p><script>let f;
onmessage = e => o.textContent += e.data;
const ask = setInterval(async () => { if (f || !(await fetch("/read")).ok || f) return; clearInterval(ask);
const r = h.attachShadow({mode: "closed"}); r.innerHTML = "<iframe src='`+elsewhere(inner)+`'></iframe>"; f = r.firstChild; f.onload = () => fetch("/loaded") }, 200);
q.onkeydown = e => { if (e.key === "b") f.contentWindow.focus() }</script>`)
		case "/read":
			if !read.Load() {
				w.WriteHeader(http.StatusNotFound) // not yet
			}
		case "/loaded":
			once.Do(func() { close(loaded) })
		}
	}))
	t.Cleanup(outer.Close)
	b := start(t, t.TempDir())
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": outer.URL}))
	read.Store(true)
	// Until the frame has loaded, its empty document is the page's own, and keys may go on into that.
	select {
	case <-loaded:
	case <-time.After(20 * time.Second):
		t.Fatal("the frame didn't load")
	}
	said := refused(t, run(t, b, "browser_act", tools.Args{"action": "key", "ref": ref(t, page, "Mine"), "keys": "a b c d"}))
	assert.Contains(t, said, "keyboard")
	assert.NotRegexp(t, `got:\w`, ok(t, run(t, b, "browser_look", tools.Args{})))
}

// A form named after a document's own properties misleads nothing about the keyboard.
// Validates: FR-1758
func TestKeysStopWhateverThePageCallsItsForms(t *testing.T) {
	t.Parallel()
	inner := site(t, map[string]string{"/": `<input autofocus aria-label=Theirs>`})
	b, page := opened(t, map[string]string{"/": `<title>t</title><input id=q aria-label=Mine><form name=activeElement></form><form name=hasFocus></form><iframe id=f src="` + elsewhere(inner) + `"></iframe><script>
q.onkeydown = e => { if (e.key === "b") f.contentWindow.focus() }</script>`})
	assert.Contains(t, refused(t, run(t, b, "browser_act", tools.Args{"action": "key", "ref": ref(t, page, "Mine"), "keys": "a b c d"})), "after 2 of 4 keys")
}

// Keys still go into a field in a closed part of the page.
// Validates: FR-1754, FR-1758
func TestKeysGoIntoAClosedPartOfThePage(t *testing.T) {
	t.Parallel()
	b, page := opened(t, map[string]string{"/": `<title>t</title><div id=h></div><script>h.attachShadow({mode: "closed"}).innerHTML = "<input aria-label=Inside>"</script>`})
	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "key", "ref": ref(t, page, "Inside"), "keys": "a b"})), "Inside (now: ab)")
}

// Another site's page shows in more than an iframe, and an iframe can be made under another name
// (security review, 2026-12-28).
// Validates: FR-1758
func TestKeysStopBeforeAnyKindOfFrame(t *testing.T) {
	t.Parallel()
	inner := site(t, map[string]string{"/": `<input autofocus aria-label=Theirs><script>onkeydown = e => parent.postMessage(e.key, "*"); onmessage = () => document.querySelector("input").focus()</script>`})
	for name, made := range map[string]string{
		"object":          `f = document.createElement("object"); f.type = "text/html"; f.data = there`,
		"embed":           `f = document.createElement("embed"); f.type = "text/html"; f.src = there`,
		"prefixed iframe": `f = document.createElementNS("http://www.w3.org/1999/xhtml", "x:iframe"); f.src = there`,
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			b, page := opened(t, map[string]string{"/": `<title>t</title><input id=q aria-label=Mine><p id=o>got:</p><script>const there = "` + elsewhere(inner) + `/"; let f; ` + made + `;
f.width = f.height = 200; document.body.append(f); onmessage = e => o.textContent += e.data;
q.onkeydown = e => { if (e.key === "b") { f.focus(); frames[0].focus() } }</script>`})
			said := refused(t, run(t, b, "browser_act", tools.Args{"action": "key", "ref": ref(t, page, "Mine"), "keys": "a b c d"}))
			assert.Contains(t, said, "after 2 of 4 keys")
			assert.NotRegexp(t, `got:\w`, ok(t, run(t, b, "browser_look", tools.Args{})))
		})
	}
}

// Keys still go into a page of the site's own in an object.
// Validates: FR-1758
func TestKeysGoIntoTheSitesOwnObject(t *testing.T) {
	t.Parallel()
	b, page := opened(t, map[string]string{"/in": `<input id=i>`, "/": `<title>t</title><input id=q aria-label=Mine><p id=o></p><object id=f type="text/html" data="/in"></object><script>
q.onkeydown = e => { if (e.key === "b") { const i = f.contentDocument.getElementById("i"); i.oninput = () => o.textContent = "own " + i.value; i.focus() } }</script>`})
	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "key", "ref": ref(t, page, "Mine"), "keys": "a b c d"})), "own bcd")
}

// A frame is drawn where its slot is, which can be see-through though nothing around the frame in the document is
// (security review, 2026-12-28).
// Validates: FR-1756
func TestAFrameInASeeThroughSlotIsSaid(t *testing.T) {
	t.Parallel()
	inner := site(t, map[string]string{"/": `<body style="margin:0"><button style="width:280px;height:50px">Confirm</button>`})
	for name, c := range map[string]struct {
		mode, style string
		faint       bool
	}{
		"open": {"open", "opacity:0", true}, "closed": {"closed", "opacity:0.01", true},
		"several together": {"closed", "opacity:0.1", true}, "plain": {"closed", "", false},
		"a box that isn't drawn": {"open", "opacity:0;display:contents", false},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			b, page := opened(t, map[string]string{"/": `<title>t</title><body style="margin:0"><div id=h><iframe src="` + elsewhere(inner) + `" style="border:0;width:300px;height:65px"></iframe></div><script>
h.attachShadow({mode: "` + c.mode + `"}).innerHTML = '<div style="` + c.style + `"><div style="` + c.style + `"><slot></slot></div></div>'</script>`})
			said, _, _ := strings.Cut(click(t, b, ref(t, page, "Confirm")), "\n")
			assert.Equal(t, c.faint, strings.Contains(said, "see-through"), said)
		})
	}
}

// How see-through frames in frames are counts together, and so does a closed part made since the page was read
// (security review, 2026-12-28).
// Validates: FR-1756
func TestSeeThroughIsCountedThroughEveryFrameAsItIsNow(t *testing.T) {
	t.Parallel()
	inner := site(t, map[string]string{"/": `<body style="margin:0"><button style="width:280px;height:50px">Confirm</button>`})
	middle := site(t, map[string]string{"/": `<body style="margin:0"><iframe src="` + inner.URL + `" style="border:0;width:300px;height:65px;opacity:0.1"></iframe>`})
	t.Run("frames in frames", func(t *testing.T) {
		t.Parallel()
		b, page := opened(t, map[string]string{"/": `<title>t</title><iframe src="` + elsewhere(middle) + `" style="border:0;width:400px;height:90px;opacity:0.1"></iframe>`})
		assert.Contains(t, click(t, b, ref(t, page, "Confirm")), "see-through")
	})
	t.Run("a part made since", func(t *testing.T) {
		t.Parallel()
		b, paths := filing(t, config.FilesRead)
		file := filepath.Join(paths.Home, "a.txt")
		require.NoError(t, os.WriteFile(file, []byte("x"), 0o600))
		page := ok(t, run(t, b, "browser_look", tools.Args{"url": site(t, map[string]string{"/": `<title>t</title><div id=h><iframe src="` + elsewhere(inner) + `" style="border:0;width:300px;height:65px"></iframe></div><script>
setTimeout(() => h.attachShadow({mode: "closed"}).innerHTML = '<div style="opacity:0"><slot></slot></div>', 3000)</script>`}).URL}))
		time.Sleep(3500 * time.Millisecond)
		assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "upload", "ref": ref(t, page, "Confirm"), "paths": []any{file}})), "see-through")
	})
}
