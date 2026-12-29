package browser

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

// family is a site with many pages whose own script also asks for something all the time. It notes when each was asked for.
type family struct {
	mu   sync.Mutex
	came map[string][]time.Time
}

func (f *family) at(path string) []time.Time {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]time.Time{}, f.came[path]...)
}

func familySite(t *testing.T) (*family, string) {
	t.Helper()
	f := &family{came: map[string][]time.Time{}}
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.mu.Lock()
		kind := strings.SplitN(r.URL.Path, "/", 3)[1]
		f.came[kind] = append(f.came[kind], time.Now())
		f.mu.Unlock()
		w.Header().Set("Content-Type", "text/html")
		switch kind {
		case "moved":
			http.Redirect(w, r, "/page/moved", http.StatusFound)
		case "":
			_, _ = fmt.Fprint(w, `<title>Family</title><p>The Pine family</p><script src="/own.js"></script>`)
		case "file":
			_, _ = fmt.Fprint(w, "a file")
		case "own.js":
			w.Header().Set("Content-Type", "text/javascript")
			_, _ = fmt.Fprint(w, `setInterval(() => fetch("/news"), 100); new Worker("/worker.js")`)
		case "worker.js":
			w.Header().Set("Content-Type", "text/javascript")
			_, _ = fmt.Fprint(w, `setInterval(() => fetch("/background"), 100)`)
		default:
			_, _ = fmt.Fprintf(w, `<title>Page</title><p>%s</p>`, r.URL.Path)
		}
	}))
	t.Cleanup(s.Close)
	return f, s.URL
}

func apart(t *testing.T, times []time.Time, least, most time.Duration) {
	t.Helper()
	for i := 1; i < len(times); i++ {
		gap := times[i].Sub(times[i-1])
		assert.GreaterOrEqual(t, gap, least, "page %d", i)
		assert.Less(t, gap, most+500*time.Millisecond, "page %d", i)
	}
}

// Asked to leave 8 to 12 seconds between pages, an AI's loop left 2 to 3 (fixtures/issues/a-script-hurries-between-pages).
// Validates: FR-1769
func TestAScriptsPagesKeepTheirPause(t *testing.T) {
	t.Parallel()
	for name, loop := range map[string]string{
		"one after the other": `for (let i = 0; i < 4; i++) await (await fetch("/page/" + i)).text(); "read"`,
		"together":            `await Promise.all([0, 1, 2, 3].map(async i => (await fetch("/page/" + i)).text())); "read"`,
		"from a timer":        `await new Promise(done => { let n = 0; const go = () => { fetch("/page/" + n); ++n < 4 ? setTimeout(go, 10) : setTimeout(done, 4000) }; go() }); "read"`,
		"old requests":        `for (let i = 0; i < 4; i++) await new Promise(done => { const x = new XMLHttpRequest(); x.open("GET", "/page/" + i); x.onload = done; x.send() }); "read"`,
		"in a frame":          `for (let i = 0; i < 4; i++) await new Promise(done => { const f = document.createElement("iframe"); f.onload = done; f.src = "/page/" + i; document.body.append(f) }); "read"`,
		"by a promise":        `await Promise.all([0, 1, 2, 3].map(i => Promise.resolve("/page/" + i).then(fetch).then(r => r.text()))); "read"`,
		"nobody awaits it":    `(async () => { for (let i = 0; i < 4; i++) await fetch("/page/" + i) })(); "read"`,
		"redirected":          `for (let i = 0; i < 4; i++) await (await fetch("/moved/" + i)).text(); "read"`,
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			site, address := familySite(t)
			b := start(t, t.TempDir())
			page := pageName(t, ok(t, run(t, b, "browser_look", tools.Args{"url": address})))
			said := ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "page": page, "code": loop, "pause": 0.6, "pause_most": 0.9}))
			assert.Contains(t, said, "The script got 4 pages, with 0.6 to 0.9 seconds between them")
			assert.Contains(t, said, "\nread")
			times := site.at("page")
			assert.Len(t, times, 4)
			apart(t, times, 600*time.Millisecond, 900*time.Millisecond)
			news := site.at("news")
			assert.Greater(t, len(news), 12, "what the page itself asks for goes on")
			assert.Greater(t, len(site.at("background")), 12, "also in a worker")
		})
	}
}

// Validates: FR-1769
func TestAPauseCountsForAllPagesOfASite(t *testing.T) {
	t.Parallel()
	site, address := familySite(t)
	b := start(t, t.TempDir())
	page := pageName(t, ok(t, run(t, b, "browser_look", tools.Args{"url": address})))
	other := pageName(t, ok(t, run(t, b, "browser_look", tools.Args{"url": address})))
	began := time.Now()
	said := ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "page": page, "code": `await fetch("/page/1"); 1`, "pause": 1}))
	assert.Contains(t, said, "The script got 1 page.")
	ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "page": other, "code": `await fetch("/page/2"); 1`, "pause": 1}))
	times := site.at("page")
	assert.Less(t, times[0].Sub(began), 2*time.Second)
	apart(t, append(site.at("")[1:], times...), time.Second, 3*time.Second)

	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "page": page, "code": `1 + 1`, "pause": 1})), "The script got no page.")
	// A script has ended when a loop that it doesn't await has.
	ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "page": page, "code": `(async () => { for (let i = 0; i < 3; i++) await fetch("/late/" + i) })(); 1`, "pause": 1}))
	late := site.at("late")
	assert.Len(t, late, 3)
	apart(t, late, time.Second, time.Second)

	b.limit = 6 * time.Second // a script gets 2 of them before the answer
	said = ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "page": page, "code": `for (let i = 0; i < 4; i++) await fetch("/long/" + i); 1`, "pause": 1}))
	assert.Regexp(t, `(?s)The script got [12] pages?.*hasn't ended`, said)
	assert.Contains(t, ok(t, run(t, b, "browser_check", tools.Args{"page": page})), "The script got 4 pages, with 1 seconds between them")

	// Another address ends it, and a script without a pause never had one.
	ok(t, run(t, b, "browser_look", tools.Args{"page": page, "url": address}))
	said = ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "page": page, "code": `for (let i = 0; i < 5; i++) await fetch("/quick/" + i); 1`}))
	assert.NotContains(t, said, "The script got")
	quick := site.at("quick")
	assert.Less(t, quick[4].Sub(quick[0]), 500*time.Millisecond)
}

// Validates: FR-1769
func TestWhatIsGivenUpTakesNoPause(t *testing.T) {
	t.Parallel()
	site, address := familySite(t)
	b := start(t, t.TempDir())
	page := pageName(t, ok(t, run(t, b, "browser_look", tools.Args{"url": address})))
	script := func(code string) string {
		return ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "page": page, "code": code, "pause": 1}))
	}
	said := script(`await Promise.allSettled([0, 1, 2, 3].map(i => fetch("/late/" + i, {signal: AbortSignal.timeout(200)}))); 1`)
	assert.Contains(t, said, "The script got no page.")
	assert.Empty(t, site.at("late"))

	// The page goes elsewhere while pages wait: they are never asked for, and the next one has only its own pause.
	b.limit = 6 * time.Second // a script gets 2 of them before the answer
	script(`for (let i = 0; i < 6; i++) fetch("/left/" + i); 1`)
	b.limit = answerWithin
	ok(t, run(t, b, "browser_look", tools.Args{"page": page, "url": address}))
	began := time.Now()
	assert.Contains(t, script(`await fetch("/page/1"); 1`), "The script got 1 page.")
	assert.Less(t, time.Since(began), 3*time.Second)
	assert.Less(t, len(site.at("left")), 4)
}

// A save and a pause both have Chromium hold what a page asks for, and neither may undo the other's.
// Validates: FR-1769
func TestAFileIsSavedWhileAPausedScriptRuns(t *testing.T) {
	t.Parallel()
	site, address := familySite(t)
	b, _ := filing(t, config.FilesWrite)
	page := pageName(t, ok(t, run(t, b, "browser_look", tools.Args{"url": address})))
	ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "page": page, "code": `(async () => { for (let i = 0; i < 5; i++) await fetch("/late/" + i) })(); 1`, "pause": 1}))
	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "download", "page": page, "url": address + "/file"})), "Saved")
	assert.Eventually(t, func() bool { return len(site.at("late")) == 5 }, 10*time.Second, 50*time.Millisecond)
	apart(t, site.at("late"), time.Second, time.Second)
}

// Validates: FR-1769
func TestAPauseThatCantBe(t *testing.T) {
	t.Parallel()
	b, _, script, check := working(t, map[string]string{"/": `<title>Shop</title>`})
	page := tools.Args{"action": "script", "code": "1", "pause": 3, "pause_most": 2}
	assert.Contains(t, refused(t, run(t, b, "browser_act", page)), "pause_most")
	assert.Contains(t, refused(t, run(t, b, "browser_act", tools.Args{"action": "scroll", "direction": "down", "pause": 3})), "pause is for script")
	assert.Contains(t, refused(t, run(t, b, "browser_act", tools.Args{"action": "script", "code": "1", "pause": "long"})), "a number")
	assert.Contains(t, ok(t, script("1")), "\n1")
	assert.Contains(t, refused(t, check(0)), "No script")
}
