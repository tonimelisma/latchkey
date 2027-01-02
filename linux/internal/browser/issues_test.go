package browser

import (
	"encoding/json"
	"fmt"
	"image"
	_ "image/jpeg"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

// issue is a file of fixtures/issues, where each issue's README.md says what must stay true and what may change.
func issue(t *testing.T, path string) string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join("../../../fixtures/issues", path))
	require.NoError(t, err)
	return string(data)
}

// Chrome for Testing puts words between its name and its version, so its pages saw a headless browser.
// Regression for chrome_for_testing_not_recognized
func TestChromeForTestingIsRecognized(t *testing.T) {
	var lines []struct {
		Says  string `json:"says"`
		Major int    `json:"major"`
	}
	require.NoError(t, json.Unmarshal([]byte(issue(t, "chrome-for-testing-not-recognized/versions.json")), &lines))
	for _, l := range lines {
		program := filepath.Join(t.TempDir(), "browser")
		require.NoError(t, os.WriteFile(program, []byte("#!/bin/sh\necho '"+l.Says+"'\n"), 0o755)) //nolint:gosec // a stand-in program
		id := identify(program)
		assert.Equal(t, l.Major, id.major, l.Says)
		assert.Equal(t, l.Major > 0, id.userAgent != "", l.Says)
	}
}

// A chat's message box was off while the chat offered answers to choose, and the AI wasn't told.
// Validates: FR-1703
func TestAChatBoxThatIsOffGetsNothingAndIsSaid(t *testing.T) {
	b := start(t, t.TempDir())
	s := site(t, map[string]string{"/": issue(t, "chat-box-switched-off/page.html")})
	for _, address := range []string{s.URL + "/", s.URL + "/?panel"} {
		page := ok(t, run(t, b, "browser_look", tools.Args{"url": address}))
		assert.Regexp(t, `Send a message.*disabled`, page, "the list says that it is off")
		name := pageName(t, page)
		send := tools.Args{"action": "type", "page": name, "ref": ref(t, page, "Send a message"), "text": "It broke", "submit": true}

		assert.Contains(t, refused(t, run(t, b, "browser_act", send)), "turned off")
		now := ok(t, run(t, b, "browser_look", tools.Args{"page": name}))
		assert.NotContains(t, now, "Stray keys", "nothing was typed elsewhere")
		assert.NotContains(t, now, "It broke")

		ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "page": name, "ref": ref(t, page, "Something is broken")}))
		assert.Contains(t, ok(t, run(t, b, "browser_act", send)), "You: It broke", address)
	}
}

// A search page said 0 beside its loading bars, and the AI took the 0 for the result.
// Validates: FR-499
func TestLoadingBarsAreSaid(t *testing.T) {
	b := start(t, t.TempDir())
	s := site(t, map[string]string{"/": issue(t, "list-says-0-beside-loading-bars/page.html")})
	for button, says := range map[string]string{"Two come": "Ann Example, 1907", "None comes": "Nothing found"} {
		page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL}))
		inOrder(t, page, "still shows loading bars, 4 of them", marking, "Search Results (0)")
		now := ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "page": pageName(t, page), "ref": ref(t, page, button)}))
		assert.Contains(t, now, says)
		assert.NotContains(t, now, "loading bars", "an ornament and bars that nobody sees are none")
		if button == "None comes" {
			again := ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "page": pageName(t, page), "ref": ref(t, now, "Search again")}))
			assert.Contains(t, again, "still shows loading bars, 4 of them")
			assert.NotContains(t, again, unchanged, "the click brought up the bars")
		}
	}
}

// The chat's window opened, and the answer must not send the AI to press the button again.
// Validates: FR-1705, FR-1755
func TestAClickThatOpenedAWindowDidSomething(t *testing.T) {
	b := start(t, t.TempDir())
	s := site(t, map[string]string{"/": issue(t, "new-window-called-no-change/page.html")})
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL}))
	r := run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, page, "Chat with us")})
	said := ok(t, r)
	assert.Contains(t, said, "opened another")
	assert.NotContains(t, said, "may not have taken it")
	assert.Empty(t, r.Trouble)
}

// Validates: FR-1703
func TestAListThatIsOffIsNotChosenIn(t *testing.T) {
	b, _ := filing(t, config.FilesWrite)
	s := site(t, map[string]string{"/": `<select aria-label="Size" disabled><option>Small<option>Large</select>`})
	size := ref(t, ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL})), "Size")
	assert.Contains(t, refused(t, run(t, b, "browser_act", tools.Args{"action": "select", "ref": size, "text": "Large"})), "turned off")
	assert.Contains(t, refused(t, run(t, b, "browser_act", tools.Args{"action": "type", "ref": size, "text": "Large"})), "turned off")
}

// A person wanted a record of what a page showed, and the picture was in the answer only.
// Validates: FR-1745
func TestAPictureOfAPageCanBeKept(t *testing.T) {
	b, p := filing(t, config.FilesWrite)
	s := site(t, map[string]string{"/": issue(t, "picture-of-a-page-not-kept/page.html")})
	ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL}))
	keep := tools.Args{"action": "download", "screenshot": true}
	for range 2 {
		said := ok(t, run(t, b, "browser_act", keep))
		assert.Contains(t, said, filepath.Join(p.Home, "Downloads"))
	}
	files := saved(t, p)
	assert.Len(t, files, 2, "never over another")
	for name, data := range files {
		picture, _, err := image.Decode(strings.NewReader(data))
		require.NoError(t, err, name)
		assert.Greater(t, picture.Bounds().Dx(), 100)
	}
	assert.Zero(t, leftOver(t, p))

	b.Allow(config.FilesRead)
	refused(t, run(t, b, "browser_act", keep))
	assert.Len(t, saved(t, p), 2, "only where files may be changed")
}

// Validates: FR-1725
func TestAPasswordStaysUntilThePageHasReadIt(t *testing.T) {
	t.Parallel()
	page := issue(t, "password-read-after-the-press/page.html")
	s := newSecure(t, map[string]string{"example.com/": page})
	b := signedIn(t, sam)
	fill := func(address string) (name, said string) {
		shown := ok(t, run(t, b, "browser_look", tools.Args{"url": address}))
		name = pageName(t, shown)
		return name, ok(t, run(t, b, "logins_fill", tools.Args{"page": name, "field": ref(t, shown, "Password"), "fill": "password", "press": ref(t, shown, "Sign in")}))
	}
	_, said := fill(s.at("example.com"))
	assert.Contains(t, said, fmt.Sprintf("the password had %d characters", len(pretend)))

	b.limit = 9 * time.Second
	name, said := fill(s.at("example.com") + "?never")
	assert.Contains(t, said, "still turned off", "why the password is gone although the page may not have read it")
	assert.NotContains(t, said, "(hidden)", "it is emptied all the same")
	assert.NotContains(t, ok(t, run(t, b, "browser_look", tools.Args{"page": name})), "(hidden)")
}

// A list of pages with a pause between them took a call for every two, and each answer had the open page again.
// Validates: FR-1765, FR-1766, FR-1768
func TestALongListIsReadByOneScript(t *testing.T) {
	t.Parallel()
	b := start(t, t.TempDir())
	var mu sync.Mutex
	var asked []time.Time
	rules := issue(t, "a-call-for-every-two-pages/page.html")
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.URL.Path, "/item/") {
			mu.Lock()
			asked = append(asked, time.Now())
			mu.Unlock()
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		_, _ = io.WriteString(w, rules)
	}))
	t.Cleanup(s.Close)
	name := pageName(t, ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL})))
	b.limit = 6 * time.Second // of which a script gets 2 before the answer
	said := ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "page": name, "code": `window.read = []; for (let i = 0; i < 5; i++) {
  if (i) await new Promise(r => setTimeout(r, 1000)); read.push((await (await fetch("/item/" + i)).text()).length) } read.length + " read"`}))
	assert.NotContains(t, said, "Aisle", "the page was in the answer before")
	assert.Contains(t, ok(t, run(t, b, "browser_check", tools.Args{"page": name, "wait": 60})), "5 read")
	mu.Lock()
	defer mu.Unlock()
	require.Len(t, asked, 5, "one script, run once")
	for i := 1; i < len(asked); i++ {
		assert.GreaterOrEqual(t, asked[i].Sub(asked[i-1]), 950*time.Millisecond, "the pause before page %d", i)
	}
}

// A window that asked something before Latchkey's whole connection to it was made kept the click for all its time.
// Validates: FR-1704, FR-1705
func TestAWindowsFirstQuestionIsHeard(t *testing.T) {
	t.Parallel()
	var pages map[string]string
	require.NoError(t, json.Unmarshal([]byte(issue(t, "window-that-asks-at-once/pages.json")), &pages))
	const page = `<title>List</title><p id=o></p><button onclick="go()">Open</button><script>
function said(yes) { o.textContent = "it said " + yes }
function work() { const end = Date.now() + 300; while (Date.now() < end); } // a busy page: the window's process answers nothing meanwhile
function go() { %s }</script>`
	for name, code := range pages {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			b, first := opened(t, map[string]string{"/": fmt.Sprintf(page, code)})
			opener := pageName(t, first)
			began := time.Now()
			answer := click(t, b, ref(t, first, "Open"))
			if !strings.Contains(answer, "Leave the list?") { // it was read before the window asked
				answer = ok(t, run(t, b, "browser_look", tools.Args{"page": opener}))
			}
			assert.Less(t, time.Since(began), 15*time.Second)
			assert.Equal(t, 1, strings.Count(answer, "Leave the list?"), answer)
			m := regexp.MustCompile(`browser_act, page (p[a-z0-9]{3}), action dialog`).FindStringSubmatch(answer)
			require.NotNil(t, m, answer)
			assert.NotEqual(t, opener, m[1], "it is the window that asks")
			window := ok(t, run(t, b, "browser_act", tools.Args{"action": "dialog", "page": m[1], "confirm": true}))
			assert.Contains(t, window, "Answered OK")
			assert.Contains(t, ok(t, run(t, b, "browser_look", tools.Args{"page": opener})), "it said true")
			assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "page": m[1], "code": "1 + 1"})), "2", "the window can be used")
			assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "page": m[1], "code": "alert('Saved'); 3"})), "3")
		})
	}
	t.Run("an alert", func(t *testing.T) {
		t.Parallel()
		b, first := opened(t, map[string]string{"/": fmt.Sprintf(page, "open('').alert('Leaving'); said('all')")})
		began := time.Now()
		answer := click(t, b, ref(t, first, "Open"))
		assert.Less(t, time.Since(began), 15*time.Second)
		assert.Contains(t, answer, "it said all", "nobody has to answer an alert")
		m := regexp.MustCompile(`now page (p[a-z0-9]{3})`).FindStringSubmatch(answer)
		require.NotNil(t, m, answer)
		window := ok(t, run(t, b, "browser_look", tools.Args{"page": m[1]}))
		assert.Equal(t, 1, strings.Count(window, "Leaving"), window)
	})
}
