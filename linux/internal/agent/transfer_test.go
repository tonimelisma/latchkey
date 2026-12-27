package agent

import (
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/activity"
	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/files"
	"github.com/tonimelisma/latchkey/linux/internal/shell"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// moves is a server connected to a relay that takes a file's bytes, holding them while hold is open.
type moves struct {
	a    *Agent
	c    *conn
	p    config.Paths
	got  chan agentproto.Message
	body chan string
	hold chan struct{}
	// calls that run: each writes its log after its answer, so the test's folder must outlive them.
	calls sync.WaitGroup
}

func newMoves(t *testing.T, level string) *moves {
	t.Helper()
	m := &moves{got: make(chan agentproto.Message, 10), body: make(chan string, 1), hold: make(chan struct{})}
	mux := http.NewServeMux()
	mux.HandleFunc("/ws", func(w http.ResponseWriter, req *http.Request) {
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
			if msg, err := agentproto.Decode(data); err == nil {
				m.got <- msg
			}
		}
	})
	mux.HandleFunc("POST "+agentproto.TransferPath, func(_ http.ResponseWriter, req *http.Request) {
		b, _ := io.ReadAll(req.Body)
		m.body <- string(b)
		select {
		case <-m.hold:
		case <-req.Context().Done():
		}
	})
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)
	ws, resp, err := websocket.Dial(t.Context(), "ws"+strings.TrimPrefix(srv.URL, "http")+"/ws", nil)
	require.NoError(t, err)
	if resp != nil && resp.Body != nil {
		_ = resp.Body.Close()
	}
	t.Cleanup(func() { _ = ws.CloseNow() })
	m.p, m.c = config.PathsFor(t.TempDir(), "", "", ""), &conn{ws: ws}
	t.Cleanup(m.calls.Wait) // before the folder is removed
	log, err := activity.Open(activity.Files{Dir: m.p.Activity, Old: m.p.ActivityV0})
	require.NoError(t, err)
	sh := shell.New(m.p)
	t.Cleanup(sh.Close)
	m.a = &Agent{
		Paths: m.p, Log: log, Shell: sh, Files: files.New(m.p), Logger: slog.New(slog.DiscardHandler),
		running:  map[string]context.CancelFunc{},
		settings: config.Settings{Relay: srv.URL, Files: level},
	}
	return m
}

func (m *moves) next(t *testing.T) agentproto.Message {
	t.Helper()
	select {
	case msg := <-m.got:
		return msg
	case <-time.After(5 * time.Second):
		t.Fatal("the server said nothing")
		return nil
	}
}

// ask has the relay ask for a file as files_get described it.
func (m *moves) ask(t *testing.T) {
	t.Helper()
	path := filepath.Join(m.p.Home, "tax.pdf")
	require.NoError(t, os.MkdirAll(m.p.Home, 0o700))
	require.NoError(t, os.WriteFile(path, []byte("the figures"), 0o600))
	var get tools.Tool
	for _, tool := range m.a.Files.Tools(config.FilesWrite) {
		if tool.Def.Name == agentproto.ToolFilesGet {
			get = tool
		}
	}
	require.NotNil(t, get.Run)
	res := get.Run(t.Context(), tools.Args{"path": path})
	require.NotNil(t, res.File, "%v", res.Content)
	args, err := json.Marshal(agentproto.TransferArgs{
		ID: "transfer_0123456789", Token: "one-time-secret", Direction: agentproto.TransferSend,
		Path: res.File.Path, Version: res.File.Version, Length: res.File.Size,
	})
	require.NoError(t, err)
	m.transfer(t, args)
}

// transfer has the relay call the transfer's tool.
func (m *moves) transfer(t *testing.T, args json.RawMessage) {
	t.Helper()
	ctx := context.WithoutCancel(t.Context())
	m.calls.Go(func() {
		m.a.call(ctx, m.c, &agentproto.Call{ID: "call_T", Tool: agentproto.TransferTool, Arguments: args, DeadlineMS: 20_000})
	})
}

func (m *moves) logged(t *testing.T) string {
	t.Helper()
	entries, _, err := m.a.Log.Files().Newest(10, func(*activity.Entry) bool { return true })
	require.NoError(t, err)
	b, err := json.Marshal(entries)
	require.NoError(t, err)
	return string(b)
}

// Validates: FR-233, FR-237
func TestATransferIsConfirmedMovedAndLogged(t *testing.T) {
	m := newMoves(t, config.FilesRead)
	close(m.hold)
	m.ask(t)
	assert.Equal(t, &agentproto.Received{ID: "call_T"}, m.next(t), "before the bytes")
	res, ok := m.next(t).(*agentproto.Result)
	require.True(t, ok)
	assert.False(t, res.IsError, "%v", res.Content)
	assert.Equal(t, "the figures", <-m.body)
	require.Eventually(t, func() bool { return strings.Contains(m.logged(t), "tax.pdf") }, 5*time.Second, 20*time.Millisecond)
	said := m.logged(t)
	assert.Contains(t, said, "11 bytes")
	for _, secret := range []string{"one-time-secret", "transfer_0123456789", "the figures", m.p.Home} {
		assert.NotContains(t, said, secret)
	}
}

// Validates: FR-232
func TestATransferNeedsTheLevelNow(t *testing.T) {
	for name, set := range map[string]func(*config.Settings){
		"files off": func(s *config.Settings) { s.Files = config.FilesOff },
		"paused":    func(s *config.Settings) { s.Paused = true },
	} {
		t.Run(name, func(t *testing.T) {
			m := newMoves(t, config.FilesWrite)
			set(&m.a.settings)
			m.ask(t)
			m.next(t)
			res, ok := m.next(t).(*agentproto.Result)
			require.True(t, ok)
			assert.True(t, res.IsError)
			assert.Empty(t, m.body, "nothing was sent")
		})
	}
}

// A transfer that fails is logged with the file's name, as one that works: its folder stays out.
//
// Validates: FR-237
func TestAFailedTransferIsLoggedWithoutItsFolder(t *testing.T) {
	m := newMoves(t, config.FilesRead)
	args, err := json.Marshal(agentproto.TransferArgs{
		ID: "transfer_0123456789", Token: "one-time-secret", Direction: agentproto.TransferSend,
		Path: filepath.Join(m.p.Home, "gone.pdf"), Version: "v", Length: 5,
	})
	require.NoError(t, err)
	m.transfer(t, args)
	require.Eventually(t, func() bool { return strings.Contains(m.logged(t), "failed after") }, 5*time.Second, 20*time.Millisecond)
	assert.Contains(t, m.logged(t), "gone.pdf")
	assert.NotContains(t, m.logged(t), m.p.Home)
}

// Validates: FR-232
func TestATransferEndsWhenTheLevelIsLowered(t *testing.T) {
	m := newMoves(t, config.FilesRead)
	m.ask(t)
	m.next(t)
	<-m.body // it is under way
	m.a.stopTransfers(config.Settings{Files: config.FilesRead})
	assert.Empty(t, m.got, "still allowed")
	m.a.stopTransfers(config.Settings{Files: config.FilesOff})
	res, ok := m.next(t).(*agentproto.Result)
	require.True(t, ok)
	assert.True(t, res.IsError)
}

// The relay's part of a files_put reaches the tool, and only from the relay.
// Validates: FR-231
func TestAPutsStageReachesTheTool(t *testing.T) {
	m := newMoves(t, config.FilesWrite)
	stage := make(chan *agentproto.Put, 1)
	m.a.toolset = map[string]tools.Tool{agentproto.ToolFilesPut: {Run: func(ctx context.Context, _ tools.Args) tools.Result {
		stage <- tools.PutOf(ctx)
		return tools.Result{}
	}}}
	want := &agentproto.Put{Stage: agentproto.PutFinish, Upload: "upload_0123456789"}
	m.a.call(t.Context(), m.c, &agentproto.Call{ID: "call_P", Tool: agentproto.ToolFilesPut, DeadlineMS: 5000, Put: want})
	assert.Equal(t, want, <-stage)
	m.a.call(t.Context(), m.c, &agentproto.Call{
		ID: "call_Q", Tool: agentproto.ToolFilesPut, DeadlineMS: 5000, Arguments: json.RawMessage(`{"put":{"stage":"finish"}}`),
	})
	assert.Nil(t, <-stage)
}
