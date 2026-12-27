package files_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"io"
	"math/rand/v2"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/files"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

const upload = "upload-0123456789abcdef"

// whole is Files with a relay that only holds the bytes of one transfer.
type whole struct {
	t     *testing.T
	home  string
	paths config.Paths
	f     *files.Files
	relay *url.URL

	got  []byte // what the server sent
	mu   sync.Mutex
	body func(w http.ResponseWriter)
}

func (w *whole) answers(body func(http.ResponseWriter)) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.body = body
}

func newWhole(t *testing.T) *whole {
	t.Helper()
	w := &whole{t: t, home: t.TempDir()}
	w.paths = config.PathsFor(w.home, "", "", "")
	w.f = files.New(w.paths)
	srv := httptest.NewServer(http.HandlerFunc(func(rw http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer once" || r.URL.Path != agentproto.TransferPath+"id" {
			http.Error(rw, "no", http.StatusNotFound)
			return
		}
		if r.Method == http.MethodGet {
			w.mu.Lock()
			body := w.body
			w.mu.Unlock()
			body(rw)
			return
		}
		b, err := io.ReadAll(r.Body)
		if err != nil {
			return
		}
		w.got = b
		rw.WriteHeader(http.StatusNoContent)
	}))
	t.Cleanup(srv.Close)
	w.relay, _ = url.Parse(srv.URL)
	return w
}

func (w *whole) run(name string, put *agentproto.Put, args tools.Args) tools.Result {
	w.t.Helper()
	for _, tool := range w.f.Tools(config.FilesWrite) {
		if tool.Def.Name == name {
			return tool.Run(tools.WithPut(context.Background(), put), args)
		}
	}
	w.t.Fatal("no tool " + name)
	return tools.Result{}
}

func (w *whole) transfer(level string, a agentproto.TransferArgs) tools.Result {
	a.ID, a.Token = "id", "once"
	r, _ := w.f.Transfer(context.Background(), level, w.relay, a)
	return r
}

func said(r tools.Result) string { return r.Content[0]["text"].(string) }

func sumOf(b []byte) string {
	s := sha256.Sum256(b)
	return base64.RawURLEncoding.EncodeToString(s[:])
}

func (w *whole) write(name string, b []byte) string {
	w.t.Helper()
	p := filepath.Join(w.home, name)
	require.NoError(w.t, os.WriteFile(p, b, 0o600))
	return p
}

func some(n int) []byte {
	b := make([]byte, n)
	_, _ = rand.NewChaCha8([32]byte{7}).Read(b)
	return b
}

// arrive stages b as the relay would for a files_put that declared the same.
func (w *whole) arrive(b []byte) tools.Result {
	w.answers(func(rw http.ResponseWriter) {
		rw.Header().Set("Content-Length", strconv.Itoa(len(b)))
		_, _ = rw.Write(b)
	})
	return w.transfer(config.FilesWrite, agentproto.TransferArgs{Direction: agentproto.TransferReceive, Upload: upload, Size: int64(len(b)), SHA256: sumOf(b)})
}

func declare(path string, b []byte, overwrite bool) tools.Args {
	return tools.Args{"path": path, "overwrite": overwrite, "file": map[string]any{
		"id": "1", "mimeType": "a/b", "size": float64(len(b)), "digest": map[string]any{"algorithm": "sha-256", "value": sumOf(b)},
	}}
}

func (w *whole) left() []string {
	var out []string
	_ = filepath.WalkDir(w.home, func(p string, d os.DirEntry, err error) error {
		if err == nil && !d.IsDir() {
			rel, _ := filepath.Rel(w.home, p)
			out = append(out, rel)
		}
		return nil
	})
	return out
}

var finish = &agentproto.Put{Stage: agentproto.PutFinish, Upload: upload}

// Validates: FR-230, FR-233
func TestAFileIsDescribedAndSent(t *testing.T) {
	w := newWhole(t)
	b := some(300_000)
	p := w.write("report.pdf", b)
	r := w.run("files_get", nil, tools.Args{"path": "~/report.pdf"})
	require.False(t, r.IsError, said(r))
	require.NotNil(t, r.File)
	assert.Equal(t, p, r.File.Path)
	assert.Equal(t, "report.pdf", r.File.Name)
	assert.Equal(t, "application/pdf", r.File.MIMEType)
	assert.EqualValues(t, len(b), r.File.Size)
	assert.Equal(t, sumOf(b), r.File.SHA256)

	part := agentproto.TransferArgs{Direction: agentproto.TransferSend, Path: p, Version: r.File.Version, Offset: 1000, Length: 5000}
	s := w.transfer(config.FilesRead, part)
	require.False(t, s.IsError, said(s))
	assert.Equal(t, b[1000:6000], w.got)

	// Changed, with its size and modified time put back.
	time.Sleep(20 * time.Millisecond) // Linux stamps changes with a clock that ticks every few milliseconds
	info, _ := os.Stat(p)
	b[5] ^= 1
	require.NoError(t, os.WriteFile(p, b, 0o600))
	require.NoError(t, os.Chtimes(p, info.ModTime(), info.ModTime()))
	s = w.transfer(config.FilesRead, part)
	assert.True(t, s.IsError)
	assert.Equal(t, agentproto.TransferChanged, s.Refusal)
}

// Validates: FR-233
func TestAFileThatChangesWhileItIsSentIsCutShort(t *testing.T) {
	w := newWhole(t)
	p := w.write("log.txt", some(20<<20))
	r := w.run("files_get", nil, tools.Args{"path": p})
	require.False(t, r.IsError, said(r))
	srv := httptest.NewServer(http.HandlerFunc(func(rw http.ResponseWriter, req *http.Request) {
		_, _ = io.ReadFull(req.Body, make([]byte, 1000))
		f, _ := os.OpenFile(p, os.O_WRONLY|os.O_APPEND, 0) //nolint:gosec // the test's own file
		_, _ = f.WriteString("more")
		_ = f.Close()
		if _, err := io.Copy(io.Discard, req.Body); err == nil {
			rw.WriteHeader(http.StatusNoContent)
			t.Error("the whole length arrived")
		}
	}))
	defer srv.Close()
	w.relay, _ = url.Parse(srv.URL)
	s := w.transfer(config.FilesRead, agentproto.TransferArgs{Direction: agentproto.TransferSend, Path: p, Version: r.File.Version, Length: r.File.Size})
	assert.Equal(t, agentproto.TransferChanged, s.Refusal, said(s))
}

// Validates: FR-230
func TestABigFileIsOfferedWithoutItsChecksum(t *testing.T) {
	w := newWhole(t)
	w.f.HashTime = time.Nanosecond
	r := w.run("files_get", nil, tools.Args{"path": w.write("big", some(100))})
	require.False(t, r.IsError, said(r))
	assert.Empty(t, r.File.SHA256)
}

// Validates: FR-231, FR-234
func TestAFileArrivesWholeUnderItsName(t *testing.T) {
	w := newWhole(t)
	b := some(300_000)
	path := filepath.Join(w.home, "new", "x.bin")
	args := declare(path, b, false)
	require.False(t, w.run("files_put", &agentproto.Put{Stage: agentproto.PutCheck}, args).IsError)
	assert.Empty(t, w.left(), "a check leaves nothing")

	r := w.arrive(b)
	require.False(t, r.IsError, said(r))
	_, err := os.Stat(path)
	require.ErrorIs(t, err, os.ErrNotExist, "no file under its name yet")

	r = w.run("files_put", finish, args)
	require.False(t, r.IsError, said(r))
	got, _ := os.ReadFile(path) //nolint:gosec // the test's own file
	assert.True(t, bytes.Equal(b, got))
	assert.Equal(t, []string{"new/x.bin"}, w.left(), "nothing else stays")
	info, _ := os.Stat(path)
	assert.NotZero(t, info.Mode().Perm()&0o400)
	assert.Zero(t, info.Mode().Perm()&0o111, "never a program")

	r = w.run("files_put", finish, declare(filepath.Join(w.home, "again"), b, false))
	assert.True(t, r.IsError, "the bytes are used once")
}

// Validates: FR-231
func TestAFileIsReplacedOnlyWhenAsked(t *testing.T) {
	w := newWhole(t)
	path := w.write("x.sh", []byte("old"))
	require.NoError(t, os.Chmod(path, 0o750)) //nolint:gosec // the mode is what is tested
	b := []byte("new bytes")
	for _, stage := range []*agentproto.Put{{Stage: agentproto.PutCheck}, finish} {
		require.False(t, w.arrive(b).IsError)
		r := w.run("files_put", stage, declare(path, b, false))
		assert.True(t, r.IsError)
		assert.Contains(t, said(r), "already exists")
	}
	assert.Equal(t, []string{"x.sh"}, w.left(), "a refused file's bytes are deleted")
	require.False(t, w.arrive(b).IsError)
	r := w.run("files_put", finish, declare(path, b, true))
	require.False(t, r.IsError, said(r))
	got, _ := os.ReadFile(path) //nolint:gosec // the test's own file
	assert.Equal(t, b, got)
	info, _ := os.Stat(path)
	assert.Equal(t, os.FileMode(0o750), info.Mode().Perm(), "the file keeps its permissions")

	r = w.run("files_put", &agentproto.Put{Stage: agentproto.PutFinish}, declare(filepath.Join(w.home, "empty"), nil, false))
	require.False(t, r.IsError, said(r))
	info, err := os.Stat(filepath.Join(w.home, "empty"))
	require.NoError(t, err)
	assert.Zero(t, info.Size())
}

// Validates: FR-234
func TestAFileThatDoesNotArriveWholeIsDeleted(t *testing.T) {
	w := newWhole(t)
	b := some(200_000)
	a := agentproto.TransferArgs{Direction: agentproto.TransferReceive, Upload: upload, Size: int64(len(b)), SHA256: sumOf(b)}
	w.answers(func(rw http.ResponseWriter) {
		rw.Header().Set("Content-Length", "200000")
		_, _ = rw.Write(b[:1000])
		panic(http.ErrAbortHandler)
	})
	r := w.transfer(config.FilesWrite, a)
	assert.True(t, r.IsError)
	assert.Empty(t, w.left())
	other := bytes.Clone(b)
	other[9] ^= 1
	w.answers(func(rw http.ResponseWriter) {
		rw.Header().Set("Content-Length", "200000")
		_, _ = rw.Write(other)
	})
	assert.Equal(t, agentproto.TransferMismatch, w.transfer(config.FilesWrite, a).Refusal)
	assert.Empty(t, w.left())
	require.False(t, w.arrive(b).IsError)
	require.NoError(t, w.f.CleanUp())
	assert.Empty(t, w.left(), "a start removes what waited")
}

// Validates: FR-232
func TestWholeFilesFollowTheRulesOfFiles(t *testing.T) {
	w := newWhole(t)
	require.NoError(t, os.MkdirAll(w.paths.Logins, 0o700))
	saved := filepath.Join(w.paths.Logins, "logins.json")
	require.NoError(t, os.WriteFile(saved, []byte("secret"), 0o600))
	link := filepath.Join(w.home, "link")
	require.NoError(t, os.Symlink(saved, link))
	for _, p := range []string{saved, link, w.home, filepath.Join(w.home, "none"), "/dev/null"} {
		assert.True(t, w.run("files_get", nil, tools.Args{"path": p}).IsError, p)
	}
	b := []byte("x")
	for _, p := range []string{w.paths.Settings, w.paths.Data, w.home, filepath.Join(w.home, "folder") + "/", ""} {
		r := w.run("files_put", &agentproto.Put{Stage: agentproto.PutCheck}, declare(p, b, true))
		assert.True(t, r.IsError, p)
	}
	assert.True(t, w.run("files_put", nil, declare(filepath.Join(w.home, "x"), b, false)).IsError, "only the relay says which half")

	file := w.write("a", b)
	send := agentproto.TransferArgs{Direction: agentproto.TransferSend, Path: file, Length: 1}
	assert.True(t, w.transfer(config.FilesOff, send).IsError)
	assert.True(t, w.transfer(config.FilesRead, agentproto.TransferArgs{Direction: agentproto.TransferReceive, Upload: upload, Size: 1}).IsError)
	names := func(level string) (out []string) {
		for _, tool := range w.f.Tools(level) {
			out = append(out, tool.Def.Name)
		}
		return out
	}
	assert.Empty(t, names(config.FilesOff))
	assert.Equal(t, []string{"files_find", "files_read", "files_get"}, names(config.FilesRead))
}
