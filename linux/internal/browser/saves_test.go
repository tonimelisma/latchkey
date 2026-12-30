package browser

import (
	"bytes"
	"context"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	cdpbrowser "github.com/chromedp/cdproto/browser"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/files"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

// filing is a browser on a server whose owner allows Files at a level.
func filing(t *testing.T, level string) (*Browser, config.Paths) {
	t.Helper()
	p := config.PathsFor(t.TempDir(), "", "", "")
	b := New(Options{
		Exec: chrome(t), Profile: p.Browser, Files: files.New(p),
		Downloads: filepath.Join(p.Home, "Downloads"), Saving: p.Saving, Flags: software(),
	})
	b.Allow(level)
	t.Cleanup(b.Close)
	return b, p
}

func saved(t *testing.T, p config.Paths) map[string]string {
	t.Helper()
	out := map[string]string{}
	list, err := os.ReadDir(filepath.Join(p.Home, "Downloads"))
	if err != nil {
		require.ErrorIs(t, err, os.ErrNotExist)
	}
	for _, e := range list {
		b, err := os.ReadFile(filepath.Join(p.Home, "Downloads", e.Name())) //nolint:gosec // the test's own folder
		require.NoError(t, err)
		out[e.Name()] = string(b)
	}
	return out
}

func leftOver(t *testing.T, p config.Paths) int {
	t.Helper()
	list, err := os.ReadDir(p.Saving)
	require.NoError(t, err)
	return len(list)
}

const shelf = `<title>Shelf</title>
<a href="/report">Report</a> <a href="/shown.txt">Shown text</a> <a href="/none">Missing</a> <a href="/tab" target=_blank>In a tab</a>
<a id=made download="made here.csv">Made</a> <button onclick="burst()">Burst</button> <button onclick="setTimeout(function(){location='/report'},8000)">Later</button>
<button onclick="location='/slow'">Slow</button> <button onclick="location='/endless'">Endless</button>
<script>
made.href = URL.createObjectURL(new Blob(['a,b\n1,2\n'], {type: 'text/csv'}));
function burst() { for (let i = 0; i < 7; i++) { let a = document.createElement('a'); a.href = 'data:text/plain,' + i; a.download = 'b' + i + '.txt'; a.click(); } }
</script>`

func shop(t *testing.T) *httptest.Server {
	t.Helper()
	mux := http.NewServeMux()
	mux.HandleFunc("/{$}", func(w http.ResponseWriter, _ *http.Request) {
		http.SetCookie(w, &http.Cookie{Name: "in", Value: "yes"})
		w.Header().Set("Content-Type", "text/html")
		_, _ = io.WriteString(w, shelf)
	})
	file := func(w http.ResponseWriter, r *http.Request) {
		if c, err := r.Cookie("in"); err != nil || c.Value != "yes" {
			http.Error(w, "sign in", http.StatusForbidden)
			return
		}
		w.Header().Set("Content-Disposition", `attachment; filename="../q3 report.pdf"`)
		_, _ = io.WriteString(w, "%PDF pretend")
	}
	mux.HandleFunc("/report", file)
	mux.HandleFunc("/tab", file)
	mux.HandleFunc("/shown.txt", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		_, _ = io.WriteString(w, "plain words")
	})
	mux.HandleFunc("/slow", func(w http.ResponseWriter, _ *http.Request) { // breaks off
		w.Header().Set("Content-Disposition", "attachment; filename=slow.bin")
		w.Header().Set("Content-Length", "1000000")
		_, _ = w.Write(make([]byte, 5000))
		w.(http.Flusher).Flush()
		time.Sleep(time.Second)
		panic(http.ErrAbortHandler)
	})
	mux.HandleFunc("/endless", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Disposition", "attachment; filename=endless.bin")
		for r.Context().Err() == nil {
			_, _ = w.Write(make([]byte, 5000))
			w.(http.Flusher).Flush()
			time.Sleep(50 * time.Millisecond)
		}
	})
	s := httptest.NewServer(mux)
	t.Cleanup(s.Close)
	return s
}

// Validates: FR-1740, FR-1741
func TestAPagesFilesAreSaved(t *testing.T) {
	t.Parallel()
	b, p := filing(t, config.FilesWrite)
	s := shop(t)
	a := ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL}))
	do := func(args tools.Args) string {
		t.Helper()
		return ok(t, run(t, b, "browser_act", args))
	}
	said := do(tools.Args{"action": "click", "ref": ref(t, a, "Report")})
	assert.Contains(t, said, filepath.Join(p.Home, "Downloads"))
	assert.Contains(t, said, "Shelf", "the page stays")
	said = do(tools.Args{"action": "download", "ref": ref(t, a, "Report")})
	assert.Contains(t, said, "report 2.pdf", "never over another")
	do(tools.Args{"action": "download", "ref": ref(t, a, "Shown text")})
	do(tools.Args{"action": "download", "ref": ref(t, a, "Made")})
	assert.Contains(t, do(tools.Args{"action": "click", "ref": ref(t, a, "In a tab")}), "report 3.pdf")
	do(tools.Args{"action": "download", "url": s.URL + "/shown.txt"})
	do(tools.Args{"action": "download"})
	assert.Contains(t, refused(t, run(t, b, "browser_act", tools.Args{"action": "download", "ref": ref(t, a, "Missing")})), "404")
	got := saved(t, p)
	pdfs := 0
	for name, body := range got {
		if strings.HasSuffix(name, ".pdf") {
			pdfs++
			assert.Equal(t, "%PDF pretend", body)
		}
	}
	assert.Equal(t, 3, pdfs, "%v", got)
	assert.Equal(t, "plain words", got["shown.txt"])
	assert.Equal(t, "plain words", got["shown 2.txt"])
	assert.Equal(t, "a,b\n1,2\n", got["made here.csv"])
	assert.Len(t, got, 7, "%v", got)
	assert.Zero(t, leftOver(t, p))
	assert.Contains(t, refused(t, run(t, b, "browser_look", tools.Args{"url": s.URL + "/report"})), "download")
	assert.Len(t, saved(t, p), 7, "looking saves nothing")
}

// Validates: FR-1741, FR-1742
func TestAPageDoesNotFillDownloadsByItself(t *testing.T) {
	t.Parallel()
	b, p := filing(t, config.FilesWrite)
	s := shop(t)
	a := ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL}))
	said := ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, a, "Slow")}))
	assert.Contains(t, said, "slow.bin")
	assert.Contains(t, said, "nothing was saved")
	assert.Empty(t, saved(t, p), "a file that broke off has no name")

	ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, a, "Later")}))
	time.Sleep(9 * time.Second)
	assert.Contains(t, ok(t, run(t, b, "browser_look", nil)), "on its own")
	assert.Empty(t, saved(t, p))

	ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, a, "Burst")}))
	// The page may start its last files after the answer: those are stopped, and removed, a moment later. finish itself
	// waits up to 6 s to hear whether a file may be kept, and on a busy computer it does.
	assert.EventuallyWithT(t, func(c *assert.CollectT) {
		list, err := os.ReadDir(p.Saving)
		require.NoError(c, err)
		assert.Empty(c, list)
	}, 15*time.Second, 20*time.Millisecond)
	assert.LessOrEqual(t, len(saved(t, p)), savesPerAction)
}

// A small file can be whole only after its save was stopped and forgotten: it is removed then too, not left in Latchkey's folder.
//
// Validates: FR-1742
func TestAFileThatArrivesAfterItsSaveWasStoppedIsRemoved(t *testing.T) {
	t.Parallel()
	b := &Browser{saves: map[string]*save{}, opts: Options{Saving: t.TempDir(), Logger: slog.New(slog.DiscardHandler)}}
	s := &save{guid: "late", name: "late.txt", over: make(chan struct{}), known: make(chan struct{})}
	b.saves[s.guid] = s
	b.stopSave(s, "the page started it on its own, not during your action")
	file := filepath.Join(b.opts.Saving, s.guid)
	require.NoError(t, os.WriteFile(file, []byte("0"), 0o600))
	b.saveEvent(t.Context(), &cdpbrowser.EventDownloadProgress{GUID: s.guid, State: cdpbrowser.DownloadProgressStateCompleted})
	assert.Eventually(t, func() bool {
		_, err := os.Stat(file)
		return errors.Is(err, os.ErrNotExist)
	}, 5*time.Second, 5*time.Millisecond)
}

// An action that never ran, because the page was already asking something, leaves no open window in
// which the page may save files on its own.
//
// Validates: FR-1742
func TestAnActionThatNeverRanLetsThePageSaveNothingLater(t *testing.T) {
	t.Parallel()
	b, _ := filing(t, config.FilesWrite)
	s := site(t, map[string]string{"/": `<title>t</title><button onclick="confirm('Sure?')">Ask</button><button>Plain</button>`})
	a := ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL}))
	ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, a, "Ask")}))
	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, a, "Plain")})), "stopped there")
	b.mu.Lock()
	defer b.mu.Unlock()
	require.Len(t, b.pages, 1)
	for _, p := range b.pages {
		assert.NotEmpty(t, p.admits(time.Now().Add(time.Hour)))
	}
}

// Validates: FR-1742, FR-1743
func TestASaveEndsWhenTheOwnerStopsIt(t *testing.T) {
	t.Parallel()
	b, p := filing(t, config.FilesWrite)
	s := shop(t)
	a := ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL}))
	var ended atomic.Bool
	go func() {
		time.Sleep(3 * time.Second)
		ended.Store(true)
		b.Allow(config.FilesRead)
	}()
	said := ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, a, "Endless")}))
	assert.True(t, ended.Load(), "the answer waited for the file")
	assert.Contains(t, said, "owner")
	assert.Empty(t, saved(t, p))
	assert.Zero(t, leftOver(t, p))
	assert.Contains(t, refused(t, run(t, b, "browser_act", tools.Args{"action": "download", "url": s.URL + "/report"})), "action must be one of")
}

const mailbox = `<title>Form</title><form method=post enctype=multipart/form-data action=/send>
<input type=file name=f aria-label="Your file" multiple><button>Send it</button></form>
<div role=button id=drop style="width:300px;height:100px">Drop here</div><p id=out></p>
<script>drop.ondragover=function(e){e.preventDefault()};drop.ondrop=async function(e){e.preventDefault();out.textContent='got '+e.dataTransfer.files[0].name+': '+await e.dataTransfer.files[0].text()+' '+e.isTrusted}</script>`

// Validates: FR-1744
func TestAPageIsGivenFiles(t *testing.T) {
	t.Parallel()
	b, p := filing(t, config.FilesRead)
	var got atomic.Value
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPost {
			f, h, err := r.FormFile("f")
			if err == nil {
				var body bytes.Buffer
				_, _ = body.ReadFrom(f)
				got.Store(h.Filename + ":" + body.String())
			}
		}
		w.Header().Set("Content-Type", "text/html")
		_, _ = io.WriteString(w, mailbox)
	}))
	t.Cleanup(s.Close)
	require.NoError(t, os.WriteFile(filepath.Join(p.Home, "cv.txt"), []byte("hello"), 0o600))
	require.NoError(t, os.MkdirAll(p.Logins, 0o700))
	hidden := filepath.Join(p.Logins, "list.json")
	require.NoError(t, os.WriteFile(hidden, []byte("pretend"), 0o600))

	a := ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL}))
	field := ref(t, a, "Your file")
	for _, path := range []string{hidden, p.Home, "~/none"} {
		refused(t, run(t, b, "browser_act", tools.Args{"action": "upload", "ref": field, "paths": []any{"~/cv.txt", path}}))
	}
	said := ok(t, run(t, b, "browser_act", tools.Args{"action": "upload", "ref": field, "paths": []any{"~/cv.txt"}}))
	assert.Contains(t, said, "cv.txt")
	assert.Nil(t, got.Load(), "nothing is sent yet")
	said = ok(t, run(t, b, "browser_act", tools.Args{"action": "upload", "ref": ref(t, a, "Drop here"), "paths": []any{"~/cv.txt"}}))
	assert.Contains(t, said, "got cv.txt: hello true")
	ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, a, "Send it")}))
	assert.Equal(t, "cv.txt:hello", got.Load())
}

// Validates: FR-1743
func TestTheBrowserMentionsFilesOnlyAsFarAsTheyAreAllowed(t *testing.T) {
	b := New(Options{Files: files.New(config.PathsFor(t.TempDir(), "", "", "")), Downloads: "x"})
	for level, want := range map[string][]bool{config.FilesOff: {false, false}, config.FilesRead: {true, false}, config.FilesWrite: {true, true}} {
		b.Allow(level)
		def := b.Tools()[1].Def
		assert.Equal(t, want, []bool{strings.Contains(def.Description, "upload"), strings.Contains(def.Description, "download")}, level)
		props := def.InputSchema.(map[string]any)["properties"].(map[string]any)
		assert.Equal(t, want, []bool{props["paths"] != nil, props["url"] != nil}, level)
	}
}

// logged calls a function at each line logged.
type logged struct {
	slog.Handler
	call func()
}

func (l logged) Handle(context.Context, slog.Record) error { l.call(); return nil }

// An answer waits until a save is over; what the save left must be gone by then, however busy the server is.
//
// Validates: FR-1742
func TestASaveIsOverOnlyOnceWhatItLeftIsGone(t *testing.T) {
	t.Parallel()
	b := &Browser{saves: map[string]*save{}}
	b.opts.Saving = t.TempDir()
	left := filepath.Join(b.opts.Saving, "id.crdownload")
	require.NoError(t, os.WriteFile(left, []byte("half"), 0o600))
	s := &save{guid: "id", name: "report.pdf", over: make(chan struct{})}
	lines := 0
	b.opts.Logger = slog.New(logged{slog.NewTextHandler(io.Discard, nil), func() {
		lines++
		if s.done() {
			assert.NoFileExists(t, left)
		}
	}})
	b.end(s, "")
	assert.Equal(t, 1, lines)
	assert.True(t, s.done())
	assert.NoFileExists(t, left)
}
