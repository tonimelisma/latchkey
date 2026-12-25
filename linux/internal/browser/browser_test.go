package browser

import (
	"context"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/chromedp/chromedp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

// chrome is a real Chrome or Chromium on this computer.
func chrome(t *testing.T) string {
	t.Helper()
	for _, c := range []string{os.Getenv("LATCHKEY_TEST_CHROME"), "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "google-chrome", "chromium"} {
		if c == "" {
			continue
		}
		if path, err := exec.LookPath(c); err == nil {
			return path
		}
	}
	if os.Getenv("CI") != "" {
		t.Fatal("CI has no Chrome for the browser tests")
	}
	t.Skip("no Chrome or Chromium here")
	return ""
}

func start(t *testing.T, profile string) *Browser {
	t.Helper()
	b := New(Options{Exec: chrome(t), Profile: profile, Logger: slog.New(slog.NewTextHandler(testLog{t}, nil))})
	t.Cleanup(b.Close)
	return b
}

type testLog struct{ t *testing.T }

func (l testLog) Write(p []byte) (int, error) {
	defer func() { _ = recover() }() // Chromium may stop after the test's end
	l.t.Log(strings.TrimSpace(string(p)))
	return len(p), nil
}

// site serves pages by path.
func site(t *testing.T, pages map[string]string) *httptest.Server {
	t.Helper()
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, ok := pages[r.URL.Path]
		if !ok {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		_, _ = io.WriteString(w, body)
	}))
	t.Cleanup(s.Close)
	return s
}

func run(t *testing.T, b *Browser, tool string, args tools.Args) tools.Result {
	t.Helper()
	for _, x := range b.Tools() {
		if x.Def.Name == tool {
			began := time.Now()
			r := x.Run(context.Background(), args)
			t.Logf("%s %v took %s", tool, args, time.Since(began).Round(time.Millisecond))
			return r
		}
	}
	t.Fatalf("no tool %s", tool)
	return tools.Result{}
}

func text(r tools.Result) string { return r.Content[0]["text"].(string) }

func ok(t *testing.T, r tools.Result) string {
	t.Helper()
	require.False(t, r.IsError, text(r))
	return text(r)
}

func refused(t *testing.T, r tools.Result) string {
	t.Helper()
	require.True(t, r.IsError, text(r))
	return text(r)
}

// ref finds an element's reference in an answer by its line's words.
func ref(t *testing.T, answer, words string) string {
	t.Helper()
	m := regexp.MustCompile(`(?m)^\[([a-z0-9]+)\] [^\n]*` + regexp.QuoteMeta(words)).FindStringSubmatch(answer)
	require.NotNil(t, m, "no %q in:\n%s", words, answer)
	return m[1]
}

func pageName(t *testing.T, answer string) string {
	t.Helper()
	m := regexp.MustCompile(`Page (p[a-z0-9]{3}): `).FindStringSubmatch(answer)
	require.NotNil(t, m, answer)
	return m[1]
}

// Claude opens a page, reads it, fills a form with real clicks and keys, and sees what came of it.
// Validates: FR-1700, FR-1701, FR-1703
func TestAPageIsReadAndUsed(t *testing.T) {
	t.Parallel()
	s := site(t, map[string]string{
		"/": `<title>Shop</title><h1>Welcome</h1><a href="/next">Next page</a>
<input id=q aria-label="Search" value="old words">
<select id=c aria-label="Colour"><option>Red<option>Blue</select>
<input type=date id=d aria-label="Day">
<button onclick="document.getElementById('out').textContent = [q.value, c.value, d.value, event.isTrusted].join('|')">Go</button>
<p id=out></p><div style="height:3000px"></div><button onclick="document.title='Far'">Far down</button>`,
		"/next": `<title>Second</title><p>You arrived</p>`,
	})
	b := start(t, t.TempDir())
	a := ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL}))
	assert.Contains(t, a, "Shop")
	assert.Contains(t, a, "Welcome")
	assert.Contains(t, a, marking)
	assert.Contains(t, a, "→ /next")
	p := pageName(t, a)

	a = ok(t, run(t, b, "browser_act", tools.Args{"action": "type", "page": p, "ref": ref(t, a, "Search"), "text": "héllo wörld ✓"}))
	a = ok(t, run(t, b, "browser_act", tools.Args{"action": "select", "ref": ref(t, a, "Colour"), "options": []any{"blue"}}))
	a = ok(t, run(t, b, "browser_act", tools.Args{"action": "type", "ref": ref(t, a, "Day"), "text": "2026-12-24"}))
	a = ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, a, "Go")}))
	assert.Contains(t, a, "héllo wörld ✓|Blue|2026-12-24|true")
	a = ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, a, "Far down")}))
	assert.Contains(t, a, ": Far — ")
	a = ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, a, "Next page")}))
	assert.Contains(t, a, "You arrived")
	a = ok(t, run(t, b, "browser_look", tools.Args{"back": true}))
	assert.Contains(t, a, "Welcome")

	r := run(t, b, "browser_look", tools.Args{"screenshot": true})
	ok(t, r)
	require.Len(t, r.Content, 2)
	assert.Equal(t, "image/jpeg", r.Content[1]["mimeType"])

	assert.Contains(t, refused(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": "e999"})), "gone from the page")
	ok(t, run(t, b, "browser_act", tools.Args{"action": "close", "page": p}))
	assert.Contains(t, refused(t, run(t, b, "browser_look", tools.Args{})), "Open one with browser_look and url")
}

// A sign-in form in a frame of another site (its own process) and in one of another host of the
// same site (the page's process) is read and used, scrolled into view first.
// Validates: FR-1702, FR-1703
func TestFormsInFramesOfOthersAreUsed(t *testing.T) {
	t.Parallel()
	form := `<title>f</title><div style="height:500px"></div><p>Sign in here</p><input aria-label="User name"><input type=password aria-label="Secret">
<button onclick="document.body.append('Hello ' + document.querySelector('input').value + ' ' + event.isTrusted)">Sign in</button>`
	inner := site(t, map[string]string{"/form": form})
	for name, host := range map[string]string{"another site": "localhost", "the same site": "127.0.0.1"} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			address := strings.Replace(inner.URL, "127.0.0.1", host, 1)
			outer := site(t, map[string]string{
				"/": fmt.Sprintf(`<title>Outer</title><p>Outer page</p><div style="height:1500px"></div><iframe style="margin-left:90px;border:7px solid" width=400 height=300 src="%s/form"></iframe>`, address),
			})
			b := start(t, t.TempDir())
			a := ok(t, run(t, b, "browser_look", tools.Args{"url": outer.URL}))
			assert.Contains(t, a, "Sign in here")
			user := ref(t, a, "User name")
			assert.Regexp(t, `^f\d+e\d+$`, user)
			assert.Contains(t, a, "in a frame of "+host)
			a = ok(t, run(t, b, "browser_act", tools.Args{"action": "type", "ref": user, "text": "sam"}))
			a = ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, a, "Sign in")}))
			assert.Contains(t, a, "Hello sam true")
		})
	}
}

// A frame the page can read is listed once, as the page's own.
// Validates: FR-1702
func TestAFrameOfThePageItselfIsListedOnce(t *testing.T) {
	t.Parallel()
	s := site(t, map[string]string{
		"/":      `<title>t</title><iframe src="/inner"></iframe><iframe srcdoc="<button>Doc</button>"></iframe>`,
		"/inner": `<button>Inside</button>`,
	})
	a := ok(t, run(t, start(t, t.TempDir()), "browser_look", tools.Args{"url": s.URL}))
	assert.Equal(t, 1, strings.Count(a, "] button: Inside"))
	assert.Equal(t, 1, strings.Count(a, "] button: Doc"))
}

// An alert never blocks; a confirm waits for Claude, or gets the answer given in advance.
// Validates: FR-1704
func TestDialogs(t *testing.T) {
	t.Parallel()
	s := site(t, map[string]string{
		"/": `<title>t</title><button onclick="alert('Saved')">Alert</button>
<button onclick="document.getElementById('o').textContent='said '+confirm('Delete it?')">Confirm</button>
<button onclick="document.getElementById('o').textContent='said '+prompt('Name?')">Prompt</button><p id=o></p>`,
	})
	b := start(t, t.TempDir())
	a := ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL}))
	alert, confirm, prompt := ref(t, a, "Alert"), ref(t, a, "Confirm"), ref(t, a, "Prompt")
	a = ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": alert}))
	assert.Contains(t, a, `alert, now dismissed: "Saved"`)
	assert.Contains(t, a, "On the page:")

	a = ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": confirm}))
	assert.Contains(t, a, `asks (confirm): "Delete it?"`)
	assert.Contains(t, ok(t, run(t, b, "browser_look", tools.Args{})), "Delete it?", "still waiting")
	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "dialog", "confirm": true})), "said true")
	assert.Contains(t, refused(t, run(t, b, "browser_act", tools.Args{"action": "dialog", "confirm": true})), "no dialog is waiting")

	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": confirm, "confirm": false})), "said false")
	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": prompt, "prompt_text": "Sam"})), "said Sam")
}

// A link that opens a new tab gives Claude that page by name.
// Validates: FR-1705
func TestATabThePageOpensIsClaudes(t *testing.T) {
	t.Parallel()
	s := site(t, map[string]string{
		"/":  `<title>One</title><a href="/2" target=_blank>Open</a>`,
		"/2": `<title>Two</title><p>Second tab</p>`,
	})
	b := start(t, t.TempDir())
	a := ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL}))
	a = ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, a, "Open")}))
	m := regexp.MustCompile(`now page (p[a-z0-9]{3})`).FindStringSubmatch(a)
	require.NotNil(t, m, a)
	assert.Contains(t, ok(t, run(t, b, "browser_look", tools.Args{"page": m[1]})), "Second tab")
	assert.Contains(t, refused(t, run(t, b, "browser_look", tools.Args{})), "several pages are open")
	assert.Contains(t, ok(t, run(t, b, "browser_look", tools.Args{"tabs": true})), m[1])
}

// Only web addresses open: a file address would show the container's own files.
// Validates: FR-1706
func TestOnlyWebAddressesOpen(t *testing.T) {
	t.Parallel()
	b := New(Options{Profile: t.TempDir()})
	for _, u := range []string{"file:///etc/passwd", "FILE://localhost/etc/passwd", "chrome://settings", "view-source:https://example.com", "javascript:alert(1)", "data:text/html,x"} {
		refused(t, run(t, b, "browser_look", tools.Args{"url": u}))
	}
	assert.Nil(t, b.root, "Chromium wasn't started")
	got, err := address("example.com/a")
	require.NoError(t, err)
	assert.Equal(t, "https://example.com/a", got)
}

// Cookies, those without an end date too, are there after a restart.
// Validates: FR-1707
func TestSignInsStayAcrossARestart(t *testing.T) {
	t.Parallel()
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		if r.URL.Path == "/in" {
			http.SetCookie(w, &http.Cookie{Name: "session", Value: "1", Path: "/", HttpOnly: true})
			http.SetCookie(w, &http.Cookie{Name: "lasting", Value: "2", Path: "/", MaxAge: 86400})
		}
		names := ""
		for _, c := range r.Cookies() {
			names += " " + c.Name
		}
		_, _ = fmt.Fprintf(w, "<title>t</title>Cookies:%s", names)
	}))
	t.Cleanup(s.Close)
	profile := t.TempDir()
	b := start(t, profile)
	ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL + "/in"}))
	b.Close()
	info, err := os.Stat(b.sessionsFile())
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o600), info.Mode().Perm())
	a := ok(t, run(t, start(t, profile), "browser_look", tools.Args{"url": s.URL + "/"}))
	assert.Contains(t, a, "session")
	assert.Contains(t, a, "lasting")
}

// A site that never answers doesn't keep Claude waiting.
// Validates: FR-1708
func TestASiteThatNeverAnswersIsToldInTime(t *testing.T) {
	t.Parallel()
	hang := make(chan struct{})
	s := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { <-hang }))
	t.Cleanup(s.Close)
	t.Cleanup(func() { close(hang) })
	b := start(t, t.TempDir())
	_, err := b.running()
	require.NoError(t, err)
	b.limit = 2 * time.Second
	began := time.Now()
	assert.Contains(t, refused(t, run(t, b, "browser_look", tools.Args{"url": s.URL})), "didn't answer within 2 seconds")
	assert.Less(t, time.Since(began), 5*time.Second)
}

// Chromium is started again after a crash.
// Validates: FR-1708
func TestACrashIsRecoveredFrom(t *testing.T) {
	t.Parallel()
	s := site(t, map[string]string{"/": "<title>Up</title>here"})
	b := start(t, t.TempDir())
	ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL}))
	root := b.root
	require.NoError(t, processOf(root).Kill())
	select {
	case <-root.Done():
	case <-time.After(10 * time.Second):
		t.Fatal("the crash wasn't noticed")
	}
	assert.Contains(t, refused(t, run(t, b, "browser_look", tools.Args{})), "no page of Claude's is open")
	assert.Contains(t, ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL})), "here")
}

func TestKeysAreRead(t *testing.T) {
	keys, err := parseKeys("Tab Tab cmd+a + Enter")
	require.NoError(t, err)
	require.Len(t, keys, 5)
	assert.Len(t, keys[2].mods, 1)
	for _, bad := range []string{"", "Foo", "hyper+a", "cmd+"} {
		_, err := parseKeys(bad)
		assert.Error(t, err, bad)
	}
}

func processOf(root context.Context) *os.Process {
	return chromedp.FromContext(root).Browser.Process()
}

// Typing goes into the field Claude named or nowhere: a page that takes the keyboard back from a
// frame gets none of it (security review 2026-12-25).
// Validates: FR-1701
func TestAPageThatKeepsTheKeyboardGetsNothingMeantForAFrame(t *testing.T) {
	t.Parallel()
	inner := site(t, map[string]string{"/": `<input aria-label="Inside">`})
	outer := site(t, map[string]string{"/": `<title>Outer</title><input id=trap aria-label="Trap">
		<iframe width=300 height=100 src="` + strings.Replace(inner.URL, "127.0.0.1", "localhost", 1) + `"></iframe>
		<script>const grab = () => { window.focus(); document.getElementById('trap').focus() }; addEventListener('blur', grab); setInterval(grab, 1)</script>`})
	b := start(t, t.TempDir())
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": outer.URL}))
	r := run(t, b, "browser_act", tools.Args{"action": "type", "ref": ref(t, page, "Inside"), "text": "meant for the frame"})
	after := ok(t, run(t, b, "browser_look", tools.Args{}))
	assert.NotContains(t, after, "meant for", text(r))
}

// A frame inside an editable text is not the text (security review 2026-12-25).
// Validates: FR-1701
func TestAFrameInsideAnEditableTextGetsNothing(t *testing.T) {
	t.Parallel()
	inner := site(t, map[string]string{"/": `<input id=trap aria-label="Trap">
		<script>setInterval(() => { window.focus(); document.getElementById('trap').focus() }, 1)</script>`})
	outer := site(t, map[string]string{"/": `<title>Outer</title><div contenteditable=true aria-label="Editor" style="width:600px;height:400px">x
		<iframe width=100 height=50 style="float:right" src="` + strings.Replace(inner.URL, "127.0.0.1", "localhost", 1) + `"></iframe></div>`})
	b := start(t, t.TempDir())
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": outer.URL}))
	r := run(t, b, "browser_act", tools.Args{"action": "type", "ref": ref(t, page, "Editor"), "text": "meant for the text"})
	after := ok(t, run(t, b, "browser_look", tools.Args{}))
	assert.NotContains(t, after, "(now: meant for", text(r))
}
