package agent

import (
	"context"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/activity"
	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/shell"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// markedAgent is an agent with a connection to a relay that only listens.
func markedAgent(t *testing.T, p config.Paths, act func()) (*Agent, *conn) {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		ws, err := websocket.Accept(w, req, nil)
		if err != nil {
			return
		}
		defer ws.CloseNow() //nolint:errcheck // the test's end
		for {
			if _, _, err := ws.Read(req.Context()); err != nil {
				return
			}
		}
	}))
	t.Cleanup(srv.Close)
	ws, resp, err := websocket.Dial(context.Background(), "ws"+strings.TrimPrefix(srv.URL, "http"), nil)
	require.NoError(t, err)
	if resp != nil && resp.Body != nil {
		_ = resp.Body.Close()
	}
	t.Cleanup(func() { _ = ws.CloseNow() })
	log, err := activity.Open(activity.Files{Dir: p.Activity, Old: p.ActivityV0})
	require.NoError(t, err)
	sh := shell.New(p)
	t.Cleanup(sh.Close)
	return &Agent{
		Paths: p, Log: log, Shell: sh, Logger: slog.New(slog.DiscardHandler), running: map[string]context.CancelFunc{},
		toolset: map[string]tools.Tool{"act": {Run: func(context.Context, tools.Args) tools.Result {
			act()
			return tools.Result{}
		}}},
	}, &conn{ws: ws}
}

func loggedCalls(t *testing.T, a *Agent) []activity.Entry {
	t.Helper()
	entries, _, err := a.Log.Files().Newest(100, func(e *activity.Entry) bool { return e.Kind == "call" })
	require.NoError(t, err)
	return entries
}

func marks(t *testing.T, p config.Paths) []string {
	t.Helper()
	found, err := filepath.Glob(filepath.Join(p.Running, "*"))
	require.NoError(t, err)
	return found
}

// The program is killed while a call runs: the call was in the relay's audit and not in the
// server's log, so the audit check reported it missing for good.
//
// Validates: FR-1050a
func TestACallCutOffByAKillIsRecordedAtTheNextStart(t *testing.T) {
	p := config.PathsFor(t.TempDir(), "", "", "")
	started, finish := make(chan struct{}), make(chan struct{})
	a, c := markedAgent(t, p, func() { close(started); <-finish })
	done := make(chan struct{})
	go func() {
		defer close(done)
		a.call(context.Background(), c, &agentproto.Call{
			ID: "call_A", Tool: "act", Client: "Claude", Arguments: []byte(`{"command":"reboot"}`), DeadlineMS: 60000,
		})
	}()
	<-started
	require.Len(t, marks(t, p), 1)
	info, err := os.Stat(marks(t, p)[0])
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o600), info.Mode().Perm())

	// As the killed program left it: a copy of its files, since this one can't be killed.
	killed := config.PathsFor(t.TempDir(), "", "", "")
	require.NoError(t, os.CopyFS(killed.Data, os.DirFS(p.Data)))
	close(finish)
	<-done

	next, _ := markedAgent(t, killed, func() {})
	<-next.recordCutOff()
	calls := loggedCalls(t, next)
	require.Len(t, calls, 1)
	e := calls[0]
	assert.Equal(t, []any{"call_A", "act", "Claude", true}, []any{e.CallID, e.Tool, e.Client, e.IsError})
	assert.JSONEq(t, `{"command":"reboot"}`, string(e.Arguments))
	assert.Contains(t, string(e.Result), "Latchkey stopped while this was running")
	assert.WithinDuration(t, time.Now(), e.At, time.Minute)
	assert.Empty(t, marks(t, killed))

	<-next.recordCutOff()
	assert.Len(t, loggedCalls(t, next), 1, "once")
}

// Validates: FR-1050a
func TestACallThatEndedLeavesNoMark(t *testing.T) {
	p := config.PathsFor(t.TempDir(), "", "", "")
	a, c := markedAgent(t, p, func() {})
	a.call(context.Background(), c, &agentproto.Call{ID: "call_A", Tool: "act", DeadlineMS: 5000})
	assert.Empty(t, marks(t, p))
	assert.Len(t, loggedCalls(t, a), 1)

	// Killed after the entry was written and before its mark was removed: not recorded twice.
	a.mark(&agentproto.Call{ID: "call_A", Tool: "act"}, time.Now())
	<-a.recordCutOff()
	assert.Len(t, loggedCalls(t, a), 1)
	assert.Empty(t, marks(t, p))
}

// A mark that isn't one is removed, and an id that isn't a plain name never reaches the disk.
//
// Validates: FR-1050a
func TestDamagedMarksAndOddIDs(t *testing.T) {
	p := config.PathsFor(t.TempDir(), "", "", "")
	a, _ := markedAgent(t, p, func() {})
	require.NoError(t, os.MkdirAll(p.Running, 0o700))
	require.NoError(t, os.WriteFile(filepath.Join(p.Running, "call_B.json"), []byte(`{"kind":"ca`), 0o600))
	require.NoError(t, os.WriteFile(filepath.Join(p.Running, "call_C.json.new"), []byte(`{}`), 0o600))
	a.mark(&agentproto.Call{ID: "../../call_D", Tool: "act"}, time.Now())
	<-a.recordCutOff()
	assert.Empty(t, marks(t, p))
	assert.Empty(t, loggedCalls(t, a))
}

// The log's file of the day after a call was cut off can't be read for a while, as on a busy disk or when it is gigabytes long.
//
// Regression for log_too_long_to_read_in_time
// Validates: FR-1050a
func TestAServerConnectsBeforeItsLogIsRead(t *testing.T) {
	hello := make(chan struct{}, 10)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hello <- struct{}{}
		w.WriteHeader(http.StatusServiceUnavailable)
	}))
	t.Cleanup(srv.Close)
	a := pairedAgent(t, config.Settings{Relay: srv.URL, DeviceID: "dev_x", Shell: config.Off, Files: config.FilesOff})
	at := time.Now().Add(-48 * time.Hour)
	a.mark(&agentproto.Call{ID: "call_A", Tool: "act"}, at)
	day := filepath.Join(a.Paths.Activity, at.UTC().Add(24*time.Hour).Format("2006-01-02")+".jsonl")
	require.NoError(t, syscall.Mkfifo(day, 0o600))

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- a.Run(ctx) }()
	select {
	case <-hello:
	case <-time.After(5 * time.Second):
		t.Error("it didn't try to connect")
	}
	assert.Len(t, marks(t, a.Paths), 1, "not yet recorded")

	// The file can be read now.
	w, err := os.OpenFile(day, os.O_WRONLY, 0) //nolint:gosec // the test's own file
	require.NoError(t, err)
	require.NoError(t, w.Close())
	require.Eventually(t, func() bool { return len(marks(t, a.Paths)) == 0 }, 5*time.Second, 10*time.Millisecond)
	cancel()
	assert.NoError(t, <-done)
	require.NoError(t, os.Remove(day))
	calls := loggedCalls(t, a)
	require.Len(t, calls, 1)
	assert.Equal(t, "call_A", calls[0].CallID)
}
