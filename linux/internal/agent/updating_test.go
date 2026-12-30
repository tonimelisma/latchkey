package agent

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/activity"
	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/devicekey"
	"github.com/tonimelisma/latchkey/linux/internal/files"
	"github.com/tonimelisma/latchkey/linux/internal/shell"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// standIn is a stand-in for the relay that welcomes one connection.
type standIn struct {
	t    *testing.T
	ws   chan *websocket.Conn
	got  chan agentproto.Message // all but the states
	conn *websocket.Conn
}

func (s *standIn) send(m agentproto.Message) {
	s.t.Helper()
	if s.conn == nil {
		select {
		case s.conn = <-s.ws:
		case <-time.After(10 * time.Second):
			s.t.Fatal("the server never connected")
		}
	}
	data, err := agentproto.Encode(m)
	require.NoError(s.t, err)
	require.NoError(s.t, s.conn.Write(context.Background(), websocket.MessageText, data))
}

func (s *standIn) next(within time.Duration) agentproto.Message {
	select {
	case m := <-s.got:
		return m
	case <-time.After(within):
		return nil
	}
}

// serve runs a paired server with Shell on against the stand-in. end ends it for the reason given; ended closes then.
func serve(t *testing.T) (relay *standIn, end context.CancelCauseFunc, ended <-chan struct{}) {
	t.Helper()
	relay = &standIn{t: t, ws: make(chan *websocket.Conn, 4), got: make(chan agentproto.Message, 20)}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		ws, err := websocket.Accept(w, req, &websocket.AcceptOptions{Subprotocols: []string{agentproto.Subprotocol}})
		if err != nil {
			return
		}
		defer ws.CloseNow() //nolint:errcheck // the test's end
		write := func(m agentproto.Message) {
			if data, err := agentproto.Encode(m); err == nil {
				_ = ws.Write(req.Context(), websocket.MessageText, data)
			}
		}
		write(&agentproto.Challenge{Nonce: "bm9uY2Vub25jZW5vbmNlbm9uY2Vub25jZW5vbmNlMTI"})
		for {
			_, data, err := ws.Read(req.Context())
			if err != nil {
				return
			}
			switch m, err := agentproto.Decode(data); m := m.(type) {
			case nil:
				t.Errorf("not understood: %v", err)
			case *agentproto.Hello:
				write(&agentproto.Welcome{HeartbeatIntervalS: 15, Name: "homeserver"})
				relay.ws <- ws
			case *agentproto.StateUpdate:
			default:
				relay.got <- m
			}
		}
	}))
	t.Cleanup(srv.Close)
	p := config.PathsFor(t.TempDir(), "", "", "")
	s := config.Defaults()
	s.Relay, s.DeviceID = srv.URL, "dev_1"
	require.NoError(t, config.Save(p, s))
	key, err := devicekey.New()
	require.NoError(t, err)
	require.NoError(t, key.Save(p.Key))
	log, err := activity.Open(activity.Files{Dir: p.Activity, Old: p.ActivityV0})
	require.NoError(t, err)
	a := &Agent{Paths: p, Version: "0.1.2", Logger: slog.New(slog.DiscardHandler), Log: log, Shell: shell.New(p), Files: files.New(p)}
	ctx, cancel := context.WithCancelCause(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		_ = a.Run(ctx)
	}()
	t.Cleanup(func() {
		cancel(nil)
		<-done
		// Run waits for no call, and one that was cut off still writes to the folder the test's end removes, or starts
		// its command.
		assert.Eventually(t, func() bool {
			a.mu.Lock()
			defer a.mu.Unlock()
			return len(a.running) == 0
		}, 10*time.Second, 5*time.Millisecond, "a call goes on after the end")
		a.Shell.Close()
	})
	return relay, cancel, done
}

func shellRun(id, command string) *agentproto.Call {
	args, _ := json.Marshal(map[string]any{"command": command, "wait": 60})
	return &agentproto.Call{ID: id, Tool: "shell_run", Arguments: args, DeadlineMS: 90_000}
}

// A server that restarts for its update says so, still answers the call that runs, and takes no other: the relay hears
// nothing of that one and gives it to the next version.
// Validates: FR-014d
func TestAnUpdateLetsTheRunningCallFinish(t *testing.T) {
	relay, end, ended := serve(t)
	relay.send(shellRun("call_A", "sleep 2; echo all done"))
	assert.Equal(t, &agentproto.Received{ID: "call_A"}, relay.next(5*time.Second))
	end(ErrUpdating)
	bye, ok := relay.next(5 * time.Second).(*agentproto.Goodbye)
	require.True(t, ok)
	assert.Equal(t, agentproto.ReasonUpdating, bye.Reason)
	relay.send(shellRun("call_B", "echo too late"))
	res, ok := relay.next(10 * time.Second).(*agentproto.Result)
	require.True(t, ok)
	assert.Equal(t, "call_A", res.ID)
	assert.Contains(t, string(res.Content), "all done")
	assert.Nil(t, relay.next(300*time.Millisecond), "nothing of the second call")
	select {
	case <-ended:
	case <-time.After(10 * time.Second):
		t.Fatal("it doesn't end")
	}
}

// Any other end is at once: the owner stopped the service.
// Validates: FR-014d
func TestAPlainStopWaitsForNoCall(t *testing.T) {
	relay, end, _ := serve(t)
	relay.send(shellRun("call_A", "sleep 60"))
	relay.next(5 * time.Second)
	end(nil)
	bye, ok := relay.next(3 * time.Second).(*agentproto.Goodbye)
	require.True(t, ok)
	assert.Equal(t, agentproto.ReasonUserQuit, bye.Reason)
}

// The relay is about to restart: a call that waits for a command answers at once, and the command goes on.
// Validates: FR-014c
func TestAWaitingCallAnswersWhenTheRelayWrapsUp(t *testing.T) {
	relay, _, _ := serve(t)
	relay.send(shellRun("call_A", "echo begun; sleep 60"))
	relay.next(5 * time.Second)
	time.Sleep(time.Second)
	relay.send(&agentproto.WrapUp{})
	res, ok := relay.next(3 * time.Second).(*agentproto.Result)
	require.True(t, ok)
	assert.Contains(t, string(res.Content), "begun")
	assert.Contains(t, string(res.Content), "Still running as job")
}
