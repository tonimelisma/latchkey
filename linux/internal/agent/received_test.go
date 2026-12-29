package agent

import (
	"context"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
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

// relayFor is a connection to a stand-in for the relay, and what the server sends it.
func relayFor(ctx context.Context, t *testing.T) (*websocket.Conn, chan agentproto.Message) {
	t.Helper()
	got := make(chan agentproto.Message, 10)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		ws, err := websocket.Accept(w, req, nil)
		if err != nil {
			return
		}
		defer ws.CloseNow() //nolint:errcheck // the test's end
		for {
			_, data, err := ws.Read(req.Context())
			if err != nil {
				return
			}
			if m, err := agentproto.Decode(data); err == nil {
				got <- m
			}
		}
	}))
	t.Cleanup(srv.Close)
	ws, resp, err := websocket.Dial(ctx, "ws"+strings.TrimPrefix(srv.URL, "http"), nil)
	require.NoError(t, err)
	if resp != nil && resp.Body != nil {
		_ = resp.Body.Close()
	}
	t.Cleanup(func() { _ = ws.CloseNow() })
	return ws, got
}

// The relay learns that the server has a call while the call still runs, so a call it never
// confirmed is one that never got here.
// Validates: FR-022e
func TestACallIsConfirmedBeforeItEnds(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	ws, got := relayFor(ctx, t)
	p := config.PathsFor(t.TempDir(), "", "", "")
	log, err := activity.Open(activity.Files{Dir: p.Activity, Old: p.ActivityV0})
	require.NoError(t, err)
	sh := shell.New(p)
	t.Cleanup(sh.Close)
	finish := make(chan struct{})
	a := &Agent{
		Paths: p, Log: log, Shell: sh, Logger: slog.New(slog.DiscardHandler), running: map[string]context.CancelFunc{},
		toolset: map[string]tools.Tool{"wait": {Run: func(context.Context, tools.Args) tools.Result {
			<-finish
			return tools.Result{}
		}}},
	}
	done := make(chan struct{})
	go func() {
		defer close(done)
		a.call(ctx, &conn{ws: ws}, &agentproto.Call{ID: "call_A", Tool: "wait", DeadlineMS: 5000})
	}()
	next := func() agentproto.Message {
		select {
		case m := <-got:
			return m
		case <-time.After(3 * time.Second):
			return nil
		}
	}
	assert.Equal(t, &agentproto.Received{ID: "call_A"}, next())
	close(finish)
	res, ok := next().(*agentproto.Result)
	require.True(t, ok, "then the answer")
	assert.Equal(t, "call_A", res.ID)
	<-done
}

// A call that can't be confirmed isn't run: the relay records it as one that never got here, so
// running it would leave the relay's audit saying nothing happened (a command that kills the
// program would be in neither log). The server's log says it wasn't run.
// Validates: FR-022e
func TestACallThatCannotBeConfirmedIsNotRun(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if ws, err := websocket.Accept(w, req, nil); err == nil {
			_ = ws.CloseNow()
		}
	}))
	t.Cleanup(srv.Close)
	ws, resp, err := websocket.Dial(ctx, "ws"+strings.TrimPrefix(srv.URL, "http"), nil)
	require.NoError(t, err)
	if resp != nil && resp.Body != nil {
		_ = resp.Body.Close()
	}
	_ = ws.CloseNow()

	p := config.PathsFor(t.TempDir(), "", "", "")
	log, err := activity.Open(activity.Files{Dir: p.Activity, Old: p.ActivityV0})
	require.NoError(t, err)
	sh := shell.New(p)
	t.Cleanup(sh.Close)
	ran := false
	a := &Agent{
		Paths: p, Log: log, Shell: sh, Logger: slog.New(slog.DiscardHandler), running: map[string]context.CancelFunc{},
		toolset: map[string]tools.Tool{"act": {Run: func(context.Context, tools.Args) tools.Result {
			ran = true
			return tools.Result{}
		}}},
	}
	a.call(ctx, &conn{ws: ws}, &agentproto.Call{ID: "call_A", Tool: "act", DeadlineMS: 5000})
	assert.False(t, ran)
	entries, _, err := log.Files().Newest(10, func(e *activity.Entry) bool { return e.Kind == "call" })
	require.NoError(t, err)
	require.Len(t, entries, 1)
	assert.Equal(t, "call_A", entries[0].CallID)
	assert.Contains(t, string(entries[0].Result), "Nothing was done")
}

// The owner pauses, or the call is cancelled, while the confirmation waits to be sent: the call
// isn't run.
// Validates: FR-022e, FR-1034
func TestAPauseOrCancelDuringTheConfirmationHolds(t *testing.T) {
	for name, stop := range map[string]func(*Agent){
		"pause":  func(a *Agent) { a.settings.Paused = true },
		"cancel": func(a *Agent) { a.running["call_A"]() },
	} {
		t.Run(name, func(t *testing.T) {
			ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			defer cancel()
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
			ws, resp, err := websocket.Dial(ctx, "ws"+strings.TrimPrefix(srv.URL, "http"), nil)
			require.NoError(t, err)
			if resp != nil && resp.Body != nil {
				_ = resp.Body.Close()
			}
			t.Cleanup(func() { _ = ws.CloseNow() })
			p := config.PathsFor(t.TempDir(), "", "", "")
			log, err := activity.Open(activity.Files{Dir: p.Activity, Old: p.ActivityV0})
			require.NoError(t, err)
			sh := shell.New(p)
			t.Cleanup(sh.Close)
			ran := false
			a := &Agent{
				Paths: p, Log: log, Shell: sh, Logger: slog.New(slog.DiscardHandler), running: map[string]context.CancelFunc{},
				toolset: map[string]tools.Tool{"act": {Run: func(context.Context, tools.Args) tools.Result {
					ran = true
					return tools.Result{}
				}}},
			}
			c := &conn{ws: ws}
			c.mu.Lock() // another frame is going out: the confirmation waits
			done := make(chan struct{})
			go func() {
				defer close(done)
				a.call(ctx, c, &agentproto.Call{ID: "call_A", Tool: "act", DeadlineMS: 5000})
			}()
			require.Eventually(t, func() bool {
				a.mu.Lock()
				defer a.mu.Unlock()
				if a.running["call_A"] == nil {
					return false
				}
				stop(a)
				return true
			}, 5*time.Second, time.Millisecond)
			c.mu.Unlock()
			<-done
			assert.False(t, ran)
		})
	}
}
