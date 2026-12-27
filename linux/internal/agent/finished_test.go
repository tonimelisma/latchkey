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

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/shell"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// A relay from before the message would close the connection over it, so only one that asks is told.
// Validates: FR-1037
func TestOnlyARelayThatAsksHearsOfLongCommands(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	got := make(chan agentproto.Message, 4)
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
	sh := shell.New(config.PathsFor(t.TempDir(), "", "", ""))
	sh.Long = time.Millisecond
	t.Cleanup(sh.Close)
	a := &Agent{Shell: sh, Logger: slog.New(slog.DiscardHandler)}
	run := sh.Tools()[0]

	a.tellFinished(ctx, &conn{ws: ws}, &agentproto.Welcome{})
	run.Run(ctx, tools.Args{"command": "echo older"})
	a.tellFinished(ctx, &conn{ws: ws}, &agentproto.Welcome{TellsFinished: true})
	run.Run(ctx, tools.Args{"command": "echo newer; exit 4"})
	select {
	case m := <-got:
		said, ok := m.(*agentproto.CommandFinished)
		require.True(t, ok, "%T", m)
		assert.Equal(t, "echo newer; exit 4", said.Command)
		assert.Equal(t, 4, said.Exit)
	case <-ctx.Done():
		t.Fatal("the relay wasn't told")
	}
}
