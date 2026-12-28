package browser

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

// lines are a page's record in a report, one event a line.
func lines(t *testing.T, b *Browser, name string) (string, reportPage) {
	t.Helper()
	pages, notes := b.Report([]string{name})
	require.Len(t, pages, 1, "%v", notes)
	var p reportPage
	require.NoError(t, json.Unmarshal(pages[0], &p))
	out := ""
	for _, e := range p.Record {
		out += fmt.Sprintf("%s|%s|%s|%d|%s|%s\n", e.Kind, e.Method, e.Address, e.Status, e.Type, e.Text)
	}
	return out, p
}

// signInSite is a sign-in page that refuses a name with a code in its answer, and keeps /slow waiting until the test ends.
func signInSite(t *testing.T) *httptest.Server {
	t.Helper()
	over := make(chan struct{})
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/check":
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(http.StatusBadRequest)
			_, _ = fmt.Fprint(w, `{"errors":[{"errorKey":"_ERR_NO_SUCH_USER","message":"No account for sam@example.com","code":"483920"}]}`)
		case "/slow":
			select {
			case <-over:
			case <-r.Context().Done():
			}
		case "/next":
			w.Header().Set("Content-Type", "text/html")
			_, _ = fmt.Fprint(w, "<title>Next</title><p>Next page")
		default:
			w.Header().Set("Content-Type", "text/html")
			_, _ = fmt.Fprint(w, `<title>Sign in</title><form id=f method=post action="/next?token=abc"><input aria-label=Name name=who><button id=go>Go on</button></form>
<button id=check onclick="fetch('/check?user=sam', {method: 'POST'})">Check</button><button id=slow onclick="fetch('/slow', {method: 'POST'})">Slow</button>
<input type=password aria-label=Word id=pw><input id=away aria-label=Away onfocus="check.focus()">`)
		}
	}))
	t.Cleanup(func() { close(over); s.Close() })
	return s
}

// Reports of a server's browser held no more of a page than its text: not what took a click or a key, which requests
// it brought, nor what the site refused.
// Validates: FR-1444, FR-1446c, FR-1448, FR-1764
func TestAReportSaysWhatAPageDidWithClicksAndKeys(t *testing.T) {
	b := start(t, t.TempDir())
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": signInSite(t).URL}))
	name := pageName(t, page)
	act := func(args tools.Args) tools.Result { return run(t, b, "browser_act", args) }

	ok(t, act(tools.Args{"action": "click", "ref": ref(t, page, "Check")}))
	ok(t, act(tools.Args{"action": "type", "ref": ref(t, page, "Word"), "text": "pretend-word"}))
	assert.Contains(t, refused(t, act(tools.Args{"action": "key", "ref": ref(t, page, "Away"), "keys": "Enter"})),
		`doesn't take the keyboard, so no key was pressed: button id=check "Check" has it`)
	ok(t, act(tools.Args{"action": "type", "ref": ref(t, page, "Name"), "text": "sam", "submit": true}))

	said, p := lines(t, b, name)
	t.Log(said)
	inOrder(t, said,
		"load|GET|http://127.0.0.1", "commit||", `click|||0||button id=check "Check" got it`,
		"request|POST|http", "/check?user=…|400|fetch|application/json; error codes: errorKey=_ERR_NO_SUCH_USER\n",
		"key|||0||a character went to input type=password id=pw", `keyboard|||0||button id=check "Check" got it`,
		"key|||0||Enter went to input name=who", "submit|||0||form id=f is sent to /next\n",
		"load|POST|http", "/next?token=…|200|page|text/html")
	for _, private := range []string{"sam@example.com", "483920", "token=abc", "pretend-word"} {
		assert.NotContains(t, said, private)
	}
	assert.Equal(t, []string{"pretend-word"}, p.Secrets, "for the relay to blank")
	assert.Equal(t, "own", p.Where)
	assert.Equal(t, "Next", p.Title)

	// A closed page stays for a while, and is gone from the list of pages.
	ok(t, act(tools.Args{"action": "close", "page": name}))
	_, p = lines(t, b, name)
	assert.NotEmpty(t, p.Closed)
	b.closed[0].at = time.Now().Add(-keptFor - time.Second)
	pages, notes := b.Report([]string{name})
	assert.Empty(t, pages)
	assert.Equal(t, []string{"page " + name + " isn't open any more"}, notes)
}

func inOrder(t *testing.T, text string, parts ...string) {
	t.Helper()
	for _, p := range parts {
		i := strings.Index(text, p)
		if !assert.GreaterOrEqual(t, i, 0, "no %q in order", p) {
			return
		}
		text = text[i+len(p):]
	}
}

// A sign-in's request took seconds, and the answer said that the page may not have taken the click.
// Validates: FR-1763
func TestAClickTheSiteHasntAnsweredIsNotCalledLost(t *testing.T) {
	b := start(t, t.TempDir())
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": signInSite(t).URL}))
	said := click(t, b, ref(t, page, "Slow"))
	assert.Contains(t, said, "Nothing on the page changed after the click so far.")
	assert.Regexp(t, `The page still waits for the site's answer to POST 127\.0\.0\.1:\d+/slow \(\d\.\d s so far\)\. Look again`, said)
	assert.NotContains(t, said, "may not have taken it")
	assert.Contains(t, ok(t, run(t, b, "browser_look", tools.Args{})), "still waits for the site's answer to POST")

	record, _ := lines(t, b, pageName(t, page))
	assert.Contains(t, record, "waiting|||0||Latchkey answered while the site hadn't: POST 127.0.0.1")
	assert.Contains(t, record, "/slow|0|fetch|no answer yet")
}

// Validates: FR-1446a, FR-1446b, FR-1446c
func TestARecordStaysSmallAndHoldsNoValues(t *testing.T) {
	r := newRecord()
	r.add(event{Kind: "error", Text: "the first"})
	for i := range recordLimit + 50 {
		r.add(event{Kind: "request", Status: 200, Text: fmt.Sprint(i)})
	}
	events, dropped, _ := r.reported()
	assert.Len(t, events, recordLimit+1, "what went wrong has its own room")
	assert.Equal(t, 50, dropped)

	assert.Equal(t, "https://a.test/p?user=…&…&x=…", shownAddress("https://me:word@a.test/p?user=sam&9f8e7d&x=#part"))
	assert.Equal(t, "Refused to load https://a.test/x?k=…, it said", shownText("Refused to load https://a.test/x?k=v, it said"))

	assert.Equal(t, "code=40013, reason=user.not-found, error=invalid_grant", errorCodes([]byte(`{"error":"invalid_grant","code":40013,"detail":{"reason":"user.not-found","text":"Sam"}}`)))
	for _, none := range []string{
		`not json`, `{"code":"731906"}`, `{"code":731906}`, `{"error":"No account for Sam Example"}`, `{"error":"sam@example.com"}`,
		`{"key":"` + strings.Repeat("9f8e7", 4) + `"}`, `{"user":"sam"}`,
	} {
		assert.Empty(t, errorCodes([]byte(none)), none)
	}
}
