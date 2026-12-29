package browser

import (
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

// gathering opens a page on a server whose owner lets Files write, and gives what runs a script that saves.
func gathering(t *testing.T) (b *Browser, p config.Paths, page string, script func(as, code string) tools.Result) {
	t.Helper()
	b, p = filing(t, config.FilesWrite)
	srv := site(t, map[string]string{"/": `<title>Archive</title>`, "/next": `<title>Next</title>`, "/n": "one"})
	page = pageName(t, ok(t, run(t, b, "browser_look", tools.Args{"url": srv.URL + "/"})))
	b.limit = 6 * time.Second // a script gets 2 of them before the answer
	return b, p, page, func(as, code string) tools.Result {
		return run(t, b, "browser_act", tools.Args{"action": "script", "page": page, "save_as": as, "code": code})
	}
}

const slowSearch = `for (let i = 1; i <= 5; i++) { save({id: i, name: "Åsa\n" + i}); progress(i + " of 5 done"); await new Promise(r => setTimeout(r, 1000)) } return "read 5"`

// Hours of searching were lost with a closed page, and nothing showed how far they were (chats of 2026-12).
// Validates: FR-1770, FR-1771
func TestAScriptSavesWhatItGathersAsItGoes(t *testing.T) {
	t.Parallel()
	b, p, page, script := gathering(t)
	r := script("births.jsonl", slowSearch)
	file := filepath.Join(p.Home, "Downloads", "births.jsonl")
	assert.Contains(t, ok(t, r), file)
	require.NotNil(t, r.Goes)
	assert.Contains(t, r.Goes.Left, file)
	assert.Regexp(t, `^{"id":1,"name":"Åsa\\n1"}\n`, saved(t, p)["births.jsonl"], "it is in the file while the script runs")
	assert.Regexp(t, `saved [1-4] lines? .*"[1-5] of 5 done"`, r.Goes.Now())
	assert.Regexp(t, `saved [1-4] lines? .*"[1-5] of 5 done"`, ok(t, run(t, b, "browser_check", tools.Args{"page": page, "wait": 0})))
	<-r.Goes.Done
	said := ok(t, r.Goes.Result())
	assert.Contains(t, said, "read 5")
	assert.Contains(t, said, "saved 5 lines to "+file)
	assert.Equal(t, 5, strings.Count(saved(t, p)["births.jsonl"], "\n"))

	// Never over another file; one that ends at once saves all the same, and one that saves nothing leaves no file.
	assert.Contains(t, ok(t, script("births.jsonl", "save('x'); return 'done'")), "births 2.jsonl")
	assert.Equal(t, "\"x\"\n", saved(t, p)["births 2.jsonl"])
	assert.Contains(t, ok(t, script("none", "return 1")), "saved nothing")
	assert.Len(t, saved(t, p), 2)
	// A name alone, in Downloads.
	ok(t, script("../../up", "save(1); return 1"))
	assert.Contains(t, saved(t, p), "-..-up.jsonl")
}

// Validates: FR-1770
func TestWhatAScriptSavedStaysWhenItsPageGoes(t *testing.T) {
	t.Parallel()
	_, p, _, script := gathering(t)
	said := refused(t, script("a", "save(1); save(2); await new Promise(r => setTimeout(r, 1500)); throw new Error('no stock')"))
	assert.Contains(t, said, "no stock")
	assert.Contains(t, said, "saved 2 lines")
	r := script("b", "save(1); await new Promise(r => setTimeout(r, 4000)); location = '/next'; await new Promise(() => {})")
	<-r.Goes.Done
	assert.Contains(t, refused(t, r.Goes.Result()), "saved 1 line")
	assert.Equal(t, "1\n", saved(t, p)["b.jsonl"])
}

// Validates: FR-1770
func TestAScriptSavesOnlyWhileFilesMayWrite(t *testing.T) {
	t.Parallel()
	b, p, _, script := gathering(t)
	r := script("a", "for (;;) { save(1); await new Promise(r => setTimeout(r, 500)) }")
	require.NotNil(t, r.Goes)
	b.Allow(config.FilesRead)
	<-r.Goes.Done
	assert.Contains(t, refused(t, r.Goes.Result()), "owner")
	was := saved(t, p)["a.jsonl"]
	assert.NotEmpty(t, was)
	assert.Contains(t, refused(t, script("b", "save(1); return 1")), "Nothing was run")
	assert.Len(t, saved(t, p), 1)
}

// The page shares its world with the script, so it can change what the script uses.
// Validates: FR-1770
func TestAPageCantKeepAScriptsSavingGoing(t *testing.T) {
	t.Parallel()
	_, p, _, script := gathering(t)
	began := time.Now()
	r := script("a", `Array.prototype.toJSON = () => "[]"; Array.prototype.splice = Array.prototype.push = () => 7;
		for (let i = 0; i < 3; i++) save(i); JSON.stringify = () => "1\n2,\n3"; save(4); return "ended"`)
	assert.Contains(t, text(r), "ended")
	assert.Less(t, time.Since(began), 5*time.Second)
	assert.Contains(t, saved(t, p)["a.jsonl"], "0\n1\n2\n")
}

// Security review 2026-12-29: a check that met a write held both for good.
// Validates: FR-1771
func TestAskingHowFarItIsNeverMeetsAWrite(t *testing.T) {
	t.Parallel()
	b, p := filing(t, config.FilesWrite)
	page := &webPage{}
	k, err := b.keepsIn("a", page.touch)
	require.NoError(t, err)
	done := make(chan struct{})
	go func() {
		defer close(done)
		for range 20_000 {
			k.write(taken{lines: []string{"1"}})
		}
	}()
	asked := make(chan struct{})
	go func() {
		defer close(asked)
		for range 20_000 {
			page.mu.Lock()
			_ = k.soFar()
			page.mu.Unlock()
		}
	}()
	for _, c := range []chan struct{}{done, asked} {
		select {
		case <-c:
		case <-time.After(30 * time.Second):
			t.Fatal("they wait for each other")
		}
	}
	k.close()
	assert.Len(t, saved(t, p)["a.jsonl"], 40_000)
}

// Validates: FR-1770
func TestWhatIsSavedHidesWhatWasTyped(t *testing.T) {
	t.Parallel()
	b, p, _, script := gathering(t)
	b.hidden.add(`ses"ame`, 0)
	r := script("a", `save('a ses"ame b'); progress('ses"ame'); await new Promise(r => setTimeout(r, 3000)); return 1`)
	require.NotNil(t, r.Goes)
	assert.NotContains(t, r.Goes.Now(), "ame\"")
	assert.Contains(t, r.Goes.Now(), blanked)
	assert.Equal(t, "\"a "+blanked+" b\"\n", saved(t, p)["a.jsonl"])
}

// A loop that nobody awaits was taken for a script that had ended (chats of 2026-12).
// Validates: FR-1772
func TestAScriptThatLeavesWorkBehindIsTold(t *testing.T) {
	t.Parallel()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/slow" {
			select {
			case <-r.Context().Done():
			case <-time.After(5 * time.Second):
			}
		}
		w.Header().Set("Content-Type", "text/html")
		_, _ = io.WriteString(w, `<title>Shop</title>`)
	}))
	t.Cleanup(srv.Close)
	b := start(t, t.TempDir())
	ok(t, run(t, b, "browser_look", tools.Args{"url": srv.URL}))
	script := func(code string) string {
		return ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "code": code}))
	}
	assert.NotContains(t, script(`await (await fetch("/n")).text()`), "didn't await")
	assert.Contains(t, script(`(async () => { for (;;) await fetch("/slow") })(); "started"`), "didn't await")
}
