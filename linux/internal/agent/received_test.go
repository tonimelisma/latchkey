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

// The relay learns that the server has a call while the call still runs, so a call it never
// confirmed is one that never got here.
// Validates: FR-022e
func TestACallIsConfirmedBeforeItEnds(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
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
