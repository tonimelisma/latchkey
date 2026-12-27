package hub_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http/httptest"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/events"
	"github.com/tonimelisma/latchkey/relay/internal/hub"
	"github.com/tonimelisma/latchkey/relay/internal/store"
	"github.com/tonimelisma/latchkey/relay/internal/testagent"
)

type env struct {
	t      *testing.T
	store  *store.Store
	dbPath string
	hub    *hub.Hub
	url    string
	user   store.User
	device store.Device
	agent  *testagent.Agent

	mu           sync.Mutex
	toolsChanged []string // user IDs
}

func setup(t *testing.T, tweak func(*hub.Config)) *env {
	t.Helper()
	ctx := context.Background()
	path := filepath.Join(t.TempDir(), "relay.db")
	st, err := store.Open(ctx, path)
	require.NoError(t, err)
	t.Cleanup(func() { _ = st.Close() })

	e := &env{t: t, store: st, dbPath: path}
	cfg := hub.Config{
		HandshakeTimeout:  2 * time.Second,
		HeartbeatInterval: time.Second,
		OfflineAfter:      2 * time.Second,
		PingInterval:      time.Hour,
		OnToolsChanged: func(userID string) {
			e.mu.Lock()
			defer e.mu.Unlock()
			e.toolsChanged = append(e.toolsChanged, userID)
		},
	}
	if tweak != nil {
		tweak(&cfg)
	}
	e.hub = hub.New(st, cfg)
	t.Cleanup(e.hub.Close) // before the store closes: it waits until the connections' last writes are done
	srv := httptest.NewServer(e.hub)
	t.Cleanup(srv.Close)
	e.url = "ws" + strings.TrimPrefix(srv.URL, "http")

	e.user, err = st.CreateUser(ctx, "owner@example.com", time.Now())
	require.NoError(t, err)
	e.agent = testagent.New(e.url, "")
	e.device, err = st.CreateDevice(ctx, store.NewDevice{UserID: e.user.ID, Name: "Mac", PublicKey: e.agent.PublicKeyDER()}, time.Now())
	require.NoError(t, err)
	e.agent.DeviceID = e.device.ID
	return e
}

// dial connects the agent and waits until the hub holds the connection: the handshake's
// welcome comes before the hub registers it, so a call right after a bare dial can find the
// Mac offline on a busy computer.
func (e *env) dial() *testagent.Conn {
	e.t.Helper()
	c, err := e.agent.Dial(ctxT(e.t))
	require.NoError(e.t, err)
	e.t.Cleanup(func() { _ = c.Close() })
	e.waitOnline(true)
	return c
}

// dialRejected dials and returns the close code the relay used to reject the handshake.
func (e *env) dialRejected(a *testagent.Agent) int {
	e.t.Helper()
	_, err := a.Dial(ctxT(e.t))
	require.Error(e.t, err)
	return testagent.CloseCode(err)
}

func ctxT(t *testing.T) context.Context {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	t.Cleanup(cancel)
	return ctx
}

// state is the device's stored row; before the hub's first write (it writes right after
// changing what it holds in memory) the empty one, so a test polling it waits instead of failing
// (seen on a busy 4-CPU Linux VM, 2026-11-21).
func (e *env) state() store.DeviceState {
	e.t.Helper()
	st, err := e.store.DeviceState(context.Background(), e.device.ID)
	if errors.Is(err, store.ErrNotFound) {
		return store.DeviceState{}
	}
	require.NoError(e.t, err)
	return st
}

// stored waits until the device's row in the database satisfies ok, and returns it. The hub
// changes what it holds in memory first and writes the database right after, so a test that
// goes on to read the row waits for the row, not only for Online().
func (e *env) stored(ok func(store.DeviceState) bool) store.DeviceState {
	e.t.Helper()
	var st store.DeviceState
	require.Eventually(e.t, func() bool {
		var err error
		st, err = e.store.DeviceState(context.Background(), e.device.ID)
		return err == nil && ok(st)
	}, 5*time.Second, 10*time.Millisecond, "the stored device state")
	return st
}

// connectedAndReported: the row says online and holds the state and the tool list the test
// agent sends right after connecting (its last frames).
func connectedAndReported(st store.DeviceState) bool {
	return st.Online && len(st.StateJSON) > 0 && strings.Contains(string(st.ToolsJSON), "battery_status")
}

func (e *env) waitOnline(want bool) {
	e.t.Helper()
	require.Eventually(e.t, func() bool { return e.hub.Online(e.device.ID) == want }, 5*time.Second, 10*time.Millisecond)
}

func TestHandshake(t *testing.T) {
	e := setup(t, nil)
	c := e.dial()
	assert.Equal(t, 1, c.Welcome.HeartbeatIntervalS)
	e.waitOnline(true)

	st := e.stored(connectedAndReported)
	assert.True(t, st.Online)
	assert.False(t, st.ConnectedAt.IsZero())
	var s agentproto.State
	require.NoError(t, json.Unmarshal(st.StateJSON, &s))
	assert.Equal(t, 82, s.BatteryPercent)
	var tools []*mcp.Tool
	require.NoError(t, json.Unmarshal(st.ToolsJSON, &tools))
	require.Len(t, tools, 1)
	assert.Equal(t, "battery_status", tools[0].Name)

	d, err := e.store.Device(context.Background(), e.device.ID)
	require.NoError(t, err)
	assert.Equal(t, "0.1.0-test", d.AppVersion)

	// The hub tells of the new tool list right after it wrote the row the test read above, so
	// the test waits for it (it read the row first and lost the race on a busy computer).
	require.Eventually(t, func() bool {
		e.mu.Lock()
		defer e.mu.Unlock()
		return slices.Contains(e.toolsChanged, e.user.ID)
	}, 5*time.Second, 10*time.Millisecond, "the tool list's change was told")
}

func TestHandshakeRejections(t *testing.T) {
	e := setup(t, func(c *hub.Config) { c.HandshakeTimeout = 300 * time.Millisecond })

	bad := *e.agent
	bad.BadSignature = true
	assert.Equal(t, agentproto.CloseAuthFailed, e.dialRejected(&bad), "bad signature")

	unknown := *e.agent
	unknown.DeviceID = "dev_unknown"
	assert.Equal(t, agentproto.CloseAuthFailed, e.dialRejected(&unknown), "unknown device")

	silent := *e.agent
	silent.SkipHello = true
	assert.Equal(t, agentproto.CloseHandshakeTimeout, e.dialRejected(&silent), "no hello")

	noProto := *e.agent
	noProto.NoSubprotocol = true
	assert.Equal(t, agentproto.CloseUnsupportedVersion, e.dialRejected(&noProto), "no subprotocol")

	for name, raw := range map[string]string{
		"unknown type": `{"type":"reboot"}`,
		"wrong type":   `{"type":"state","state":{}}`,
		"not json":     `hello`,
	} {
		a := *e.agent
		a.RawHello = []byte(raw)
		assert.Equal(t, agentproto.CloseProtocolViolation, e.dialRejected(&a), name)
	}

	require.NoError(t, e.store.RevokeDevice(context.Background(), e.device.ID, time.Now()))
	assert.Equal(t, agentproto.CloseAuthFailed, e.dialRejected(e.agent), "revoked device")
	assert.False(t, e.hub.Online(e.device.ID))
}

func TestProtocolViolationsAfterWelcome(t *testing.T) {
	cases := map[string]func(*testagent.Conn) error{
		"unknown type": func(c *testagent.Conn) error {
			return c.SendRaw(context.Background(), websocket.MessageText, []byte(`{"type":"reboot"}`))
		},
		"binary frame": func(c *testagent.Conn) error {
			return c.SendRaw(context.Background(), websocket.MessageBinary, []byte(`{"type":"state"}`))
		},
		"wrong direction": func(c *testagent.Conn) error {
			return c.Send(context.Background(), &agentproto.Call{ID: "x", Tool: "y", Arguments: []byte(`{}`)})
		},
		"tools not a list": func(c *testagent.Conn) error {
			return c.SendRaw(context.Background(), websocket.MessageText, []byte(`{"type":"tools","tools":"nonsense"}`))
		},
	}
	for name, send := range cases {
		t.Run(name, func(t *testing.T) {
			e := setup(t, nil)
			c := e.dial()
			require.NoError(t, send(c))
			code, err := c.Wait(ctxT(t))
			require.NoError(t, err)
			assert.Equal(t, agentproto.CloseProtocolViolation, code)
			e.waitOnline(false)
		})
	}
}

func TestOversizeFrame(t *testing.T) {
	e := setup(t, nil)
	c := e.dial()
	big := `{"type":"state","pad":"` + strings.Repeat("x", agentproto.MaxFrameBytes) + `"}`
	_ = c.SendRaw(context.Background(), websocket.MessageText, []byte(big))
	code, err := c.Wait(ctxT(t))
	require.NoError(t, err)
	assert.Equal(t, agentproto.CloseMessageTooBig, code)
}

func TestNewerConnectionReplacesOlder(t *testing.T) {
	e := setup(t, nil)
	first := e.dial()
	second := e.dial()
	code, err := first.Wait(ctxT(t))
	require.NoError(t, err)
	assert.Equal(t, agentproto.CloseReplaced, code)

	time.Sleep(100 * time.Millisecond)
	assert.True(t, e.hub.Online(e.device.ID), "the newer connection stays online")
	assert.True(t, e.stored(func(st store.DeviceState) bool { return st.Online }).Online)

	res, err := e.hub.Call(ctxT(t), e.device.ID, "battery_status", nil, time.Second, nil)
	require.NoError(t, err)
	assert.JSONEq(t, `{"battery_percent":82,"charging":false,"power_source":"battery","time_remaining_min":312}`, string(res.StructuredContent))
	_ = second
}

// Validates: FR-012, FR-020, SC-04
func TestSilentMacGoesOffline(t *testing.T) {
	e := setup(t, func(c *hub.Config) { c.OfflineAfter = 500 * time.Millisecond })
	e.agent.NoHeartbeat = true
	c := e.dial()
	e.waitOnline(true)
	connected := e.stored(connectedAndReported)

	c.Freeze()
	start := time.Now()
	e.waitOnline(false)
	assert.Less(t, time.Since(start), 2*time.Second)

	st := e.stored(func(st store.DeviceState) bool { return !st.Online })
	assert.False(t, st.Online)
	assert.Empty(t, st.OfflineReason)
	assert.Equal(t, connected.LastSeenAt, st.LastSeenAt, "last seen stays at the last frame")
}

func TestHeartbeatsKeepItOnline(t *testing.T) {
	e := setup(t, func(c *hub.Config) {
		c.HeartbeatInterval = time.Second
		c.OfflineAfter = 1500 * time.Millisecond
	})
	e.dial()
	time.Sleep(3 * time.Second)
	assert.True(t, e.hub.Online(e.device.ID))
}

// Validates: FR-020
func TestStateUpdatesAreStored(t *testing.T) {
	e := setup(t, nil)
	c := e.dial()
	s := e.agent.State
	s.BatteryPercent = 55
	require.NoError(t, c.Send(context.Background(), &agentproto.StateUpdate{State: s}))
	require.Eventually(t, func() bool {
		var got agentproto.State
		_ = json.Unmarshal(e.state().StateJSON, &got)
		return got.BatteryPercent == 55
	}, 5*time.Second, 10*time.Millisecond)
}

func TestToolsUpdate(t *testing.T) {
	e := setup(t, nil)
	c := e.dial()
	e.mu.Lock()
	e.toolsChanged = nil
	e.mu.Unlock()
	require.NoError(t, c.Send(context.Background(), &agentproto.ToolsUpdate{Tools: []*mcp.Tool{}}))
	require.Eventually(t, func() bool {
		e.mu.Lock()
		defer e.mu.Unlock()
		return len(e.toolsChanged) > 0 && string(e.state().ToolsJSON) == `[]`
	}, 5*time.Second, 10*time.Millisecond)
}

// A tool that breaks a rule costs the machine that tool, not its connection, both as it connects and
// when its list changes; the relay's log names the tool and says why.
//
// Validates: FR-091a
func TestABrokenToolIsLeftOutAndTheMachineStays(t *testing.T) {
	var logs syncBuffer
	e := setup(t, func(c *hub.Config) { c.Logger = slog.New(slog.NewTextHandler(&logs, nil)) })
	broken := func(name string) *mcp.Tool {
		return &mcp.Tool{Name: name, InputSchema: map[string]any{
			"type": "object", "properties": map[string]any{agentproto.CallerArgument: map[string]any{"type": "string"}},
		}}
	}
	stored := func(want ...string) func(store.DeviceState) bool {
		return func(st store.DeviceState) bool {
			var tools []*mcp.Tool
			if json.Unmarshal(st.ToolsJSON, &tools) != nil {
				return false
			}
			var names []string
			for _, tool := range tools {
				names = append(names, tool.Name)
			}
			return slices.Equal(names, want)
		}
	}
	sound := e.agent.Tools[0]
	e.agent.Tools = []*mcp.Tool{broken("from_hello"), sound}
	c := e.dial()
	e.stored(stored(sound.Name))
	_, err := e.hub.Call(ctxT(t), e.device.ID, sound.Name, nil, time.Second, nil)
	require.NoError(t, err, "the other tools work")
	assert.Contains(t, logs.String(), "from_hello")
	assert.Contains(t, logs.String(), "is the relay's")

	other := &mcp.Tool{Name: "other", InputSchema: map[string]any{"type": "object"}}
	require.NoError(t, c.Send(ctxT(t), &agentproto.ToolsUpdate{Tools: []*mcp.Tool{sound, broken("from_update"), other}}))
	e.stored(stored(sound.Name, other.Name))
	assert.Contains(t, logs.String(), "from_update")
	assert.True(t, e.hub.Online(e.device.ID))
}

// Validates: FR-020
func TestGoodbyeRecordsReason(t *testing.T) {
	e := setup(t, nil)
	c := e.dial()
	s := e.agent.State
	s.BatteryPercent = 14
	s.KeepAwake = agentproto.KeepAwakeOffLowBattery
	require.NoError(t, c.Send(context.Background(), &agentproto.Goodbye{Reason: agentproto.ReasonLowBattery, State: s}))
	require.NoError(t, c.Close())
	e.waitOnline(false)
	require.Eventually(t, func() bool { return !e.state().Online }, 5*time.Second, 10*time.Millisecond)
	st := e.state()
	assert.Equal(t, agentproto.ReasonLowBattery, st.OfflineReason)
	var got agentproto.State
	require.NoError(t, json.Unmarshal(st.StateJSON, &got))
	assert.Equal(t, 14, got.BatteryPercent)
}

func TestReconnectClearsOfflineReason(t *testing.T) {
	e := setup(t, nil)
	c := e.dial()
	require.NoError(t, c.Send(context.Background(), &agentproto.Goodbye{Reason: agentproto.ReasonSystemSleep, State: e.agent.State}))
	require.NoError(t, c.Close())
	require.Eventually(t, func() bool { return e.state().OfflineReason == agentproto.ReasonSystemSleep }, 5*time.Second, 10*time.Millisecond)
	e.dial()
	require.Eventually(t, func() bool { st := e.state(); return st.Online && st.OfflineReason == "" }, 5*time.Second, 10*time.Millisecond)
}

// Validates: FR-052
func TestGoodbyeUserDisconnectedRevokes(t *testing.T) {
	e := setup(t, nil)
	c := e.dial()
	require.NoError(t, c.Send(context.Background(), &agentproto.Goodbye{Reason: agentproto.ReasonUserDisconnected, State: e.agent.State}))
	code, err := c.Wait(ctxT(t))
	require.NoError(t, err)
	assert.Equal(t, agentproto.CloseRevoked, code)
	d, err := e.store.Device(context.Background(), e.device.ID)
	require.NoError(t, err)
	assert.False(t, d.RevokedAt.IsZero())
	assert.Equal(t, agentproto.CloseAuthFailed, e.dialRejected(e.agent))
}

func TestCalls(t *testing.T) {
	e := setup(t, nil)
	e.dial()

	res, err := e.hub.Call(ctxT(t), e.device.ID, "battery_status", json.RawMessage(`{}`), time.Second, nil)
	require.NoError(t, err)
	assert.False(t, res.IsError)
	assert.JSONEq(t, `[{"type":"text","text":"{\"battery_percent\":82,\"charging\":false,\"power_source\":\"battery\",\"time_remaining_min\":312}"}]`, string(res.Content))
}

// A call to an offline Mac fails at once and is not kept for later: the Mac connecting
// afterwards is never handed it.
//
// Validates: FR-025
func TestCallOffline(t *testing.T) {
	e := setup(t, nil)
	var delivered atomic.Int32
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		delivered.Add(1)
		return &agentproto.Result{ID: call.ID, Content: []byte(`[]`)}
	}
	start := time.Now()
	_, err := e.hub.Call(ctxT(t), e.device.ID, "battery_status", nil, time.Second, nil)
	require.ErrorIs(t, err, hub.ErrOffline)
	assert.Less(t, time.Since(start), 100*time.Millisecond)

	e.dial()
	time.Sleep(300 * time.Millisecond)
	assert.Zero(t, delivered.Load(), "the call made while offline is not delivered when the Mac connects")
}

// Validates: FR-011
func TestCallDeadlineCancelsAndDropsLateResult(t *testing.T) {
	e := setup(t, nil)
	release := make(chan struct{})
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		if call.Tool == "slow" {
			<-release // ignores cancel: a late result
		}
		return &agentproto.Result{ID: call.ID, Content: []byte(`[{"type":"text","text":"` + call.Tool + `"}]`)}
	}
	c := e.dial()

	start := time.Now()
	_, err := e.hub.Call(ctxT(t), e.device.ID, "slow", nil, 300*time.Millisecond, nil)
	require.ErrorIs(t, err, hub.ErrTimeout)
	assert.Less(t, time.Since(start), time.Second)

	select {
	case cancel := <-c.Cancels:
		assert.Equal(t, agentproto.CancelDeadline, cancel.Reason)
	case <-time.After(2 * time.Second):
		t.Fatal("no cancel sent")
	}
	close(release) // the late result arrives and must be ignored

	res, err := e.hub.Call(ctxT(t), e.device.ID, "fast", nil, time.Second, nil)
	require.NoError(t, err)
	assert.Contains(t, string(res.Content), "fast")
	assert.True(t, e.hub.Online(e.device.ID), "a late result is not a protocol violation")
}

func TestCallClientCancelled(t *testing.T) {
	e := setup(t, nil)
	got := make(chan struct{})
	var once sync.Once
	e.agent.Handler = func(context.Context, *agentproto.Call) *agentproto.Result {
		once.Do(func() { close(got) })
		return nil
	}
	c := e.dial()
	ctx, cancel := context.WithCancel(context.Background())
	// Cancelled once the Mac has the call: a fixed 100 ms could come first under load, and a call
	// cancelled before it is sent has nothing to cancel on the Mac.
	go func() {
		select {
		case <-got:
		case <-time.After(5 * time.Second):
		}
		cancel()
	}()
	_, err := e.hub.Call(ctx, e.device.ID, "battery_status", nil, 5*time.Second, nil)
	require.ErrorIs(t, err, context.Canceled)
	select {
	case m := <-c.Cancels:
		assert.Equal(t, agentproto.CancelClientCancelled, m.Reason)
	case <-time.After(2 * time.Second):
		t.Fatal("no cancel sent")
	}
}

func TestConcurrentCalls(t *testing.T) {
	e := setup(t, nil)
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		var n int
		_ = json.Unmarshal(call.Arguments, &n)
		time.Sleep(time.Duration(20-n) * 5 * time.Millisecond)
		return &agentproto.Result{ID: call.ID, Content: call.Arguments}
	}
	e.dial()
	var wg sync.WaitGroup
	for i := range 20 {
		wg.Go(func() {
			arg, _ := json.Marshal(i)
			res, err := e.hub.Call(ctxT(t), e.device.ID, "echo", arg, 2*time.Second, nil)
			if assert.NoError(t, err) {
				assert.JSONEq(t, string(arg), string(res.Content))
			}
		})
	}
	wg.Wait()
}

func TestProgressIsForwarded(t *testing.T) {
	e := setup(t, nil)
	var c *testagent.Conn
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		_ = c.Send(context.Background(), &agentproto.Progress{ID: call.ID, Progress: 1, Message: "half"})
		time.Sleep(50 * time.Millisecond)
		return &agentproto.Result{ID: call.ID, Content: []byte(`[]`)}
	}
	c = e.dial()
	var got []*agentproto.Progress
	_, err := e.hub.Call(ctxT(t), e.device.ID, "x", nil, time.Second, func(p *agentproto.Progress) { got = append(got, p) })
	require.NoError(t, err)
	require.Len(t, got, 1)
	assert.Equal(t, "half", got[0].Message)
}

// Validates: FR-052
func TestRevokeDuringCall(t *testing.T) {
	e := setup(t, nil)
	e.agent.Handler = func(context.Context, *agentproto.Call) *agentproto.Result { return nil }
	c := e.dial()
	go func() {
		time.Sleep(100 * time.Millisecond)
		_ = e.store.RevokeDevice(context.Background(), e.device.ID, time.Now())
		e.hub.Revoke(e.device.ID)
	}()
	_, err := e.hub.Call(ctxT(t), e.device.ID, "x", nil, 5*time.Second, nil)
	require.ErrorIs(t, err, hub.ErrRevoked)
	code, err := c.Wait(ctxT(t))
	require.NoError(t, err)
	assert.Equal(t, agentproto.CloseRevoked, code)
	assert.Equal(t, agentproto.CloseAuthFailed, e.dialRejected(e.agent), "the revoked credential is refused")
}

func TestDisconnectDuringCall(t *testing.T) {
	e := setup(t, nil)
	var c *testagent.Conn
	e.agent.Handler = func(context.Context, *agentproto.Call) *agentproto.Result {
		_ = c.Close()
		return nil
	}
	c = e.dial()
	_, err := e.hub.Call(ctxT(t), e.device.ID, "x", nil, 5*time.Second, nil)
	require.ErrorIs(t, err, hub.ErrDisconnected)
}

func TestNoticesOnConnectAndLive(t *testing.T) {
	at := time.Date(2026, 10, 19, 18, 30, 0, 0, time.UTC)
	e := setup(t, func(c *hub.Config) {
		c.NoticesOnConnect = func(_ context.Context, _ store.Device, _ time.Time) []*agentproto.Notice {
			return []*agentproto.Notice{{Kind: agentproto.NoticeAccountRecovered, At: at}}
		}
	})
	c := e.dial()
	select {
	case n := <-c.Notices:
		assert.Equal(t, agentproto.NoticeAccountRecovered, n.Kind)
		assert.Equal(t, at, n.At)
	case <-time.After(2 * time.Second):
		t.Fatal("no notice on connect")
	}
	e.waitOnline(true)
	require.NoError(t, e.hub.SendNotice(ctxT(t), e.device.ID, &agentproto.Notice{Kind: agentproto.NoticeAccountRecovered, At: at}))
	select {
	case <-c.Notices:
	case <-time.After(2 * time.Second):
		t.Fatal("no live notice")
	}
	require.ErrorIs(t, e.hub.SendNotice(ctxT(t), "dev_other", &agentproto.Notice{}), hub.ErrOffline)
}

// A panic while a connection starts (say, the MCP SDK refusing a tool) must not leave the
// connection registered as online, or make shutdown wait for it forever.
func TestPanicDuringStartLeavesNothingBehind(t *testing.T) {
	e := setup(t, func(c *hub.Config) {
		c.OnToolsChanged = func(string) { panic("tools refused") }
	})
	_, _ = e.agent.Dial(ctxT(t))
	require.Eventually(t, func() bool { return !e.hub.Online(e.device.ID) }, 5*time.Second, 10*time.Millisecond,
		"connection unregistered")
	closed := make(chan struct{})
	go func() { e.hub.Close(); close(closed) }()
	select {
	case <-closed:
	case <-time.After(5 * time.Second):
		t.Fatal("hub.Close waited forever on a connection that panicked")
	}
}

// Close returns only after every connection has recorded how it ended, also one that ended just
// before: a trace line written after Close would land in a folder already removed (the deleted
// account's, or a test's TempDir).
func TestCloseWaitsForTheLastEventOfEveryConnection(t *testing.T) {
	evStore, err := store.Open(context.Background(), filepath.Join(t.TempDir(), "events.db"))
	require.NoError(t, err)
	t.Cleanup(func() { _ = evStore.Close() })
	rec := events.New(evStore, slog.New(slog.DiscardHandler), nil)
	var traced atomic.Bool
	rec.TraceTo(func(ev store.Event) {
		if ev.Kind == events.MacDisconnected {
			time.Sleep(300 * time.Millisecond)
			traced.Store(true)
		}
	})
	e := setup(t, func(c *hub.Config) { c.Events = rec })
	c := e.dial()
	e.waitOnline(true)
	require.NoError(t, c.Close())
	e.hub.Close()
	assert.True(t, traced.Load(), "Close returned before the connection's end was recorded")
}

func TestShutdownMarksDevicesOffline(t *testing.T) {
	e := setup(t, nil)
	e.dial()
	e.waitOnline(true)
	e.hub.Close()
	e.waitOnline(false)
	require.Eventually(t, func() bool { return !e.state().Online }, 5*time.Second, 10*time.Millisecond)
}

// The signature is checked before anything else in hello is read: a stranger's hello gets 4001
// whatever its tool list holds, and the relay never builds or validates that list (FR-092).
//
// Validates: FR-092
func TestSignatureIsCheckedBeforeTheRestOfHello(t *testing.T) {
	e := setup(t, nil)
	collision := []*mcp.Tool{{Name: agentproto.RelayToolLaptopStatus, InputSchema: map[string]any{"type": "object"}}}

	stranger := *e.agent
	stranger.BadSignature = true
	stranger.Tools = collision
	assert.Equal(t, agentproto.CloseAuthFailed, e.dialRejected(&stranger), "bad signature, bad tools")

	for name, raw := range map[string]string{
		"unknown device, bad tools": `{"type":"hello","device_id":"dev_unknown","signature":"x","tools":[{"name":"laptop_status","inputSchema":{"type":"object"}}],"state":{}}`,
		"tools not even a list":     `{"type":"hello","device_id":"` + e.device.ID + `","signature":"x","tools":"nonsense","state":7}`,
	} {
		a := *e.agent
		a.RawHello = []byte(raw)
		assert.Equal(t, agentproto.CloseAuthFailed, e.dialRejected(&a), name)
	}

	mine := *e.agent
	mine.Tools = make([]*mcp.Tool, agentproto.MaxTools+1)
	assert.Equal(t, agentproto.CloseProtocolViolation, e.dialRejected(&mine), "the paired Mac's list is read, and too long")
	assert.False(t, e.hub.Online(e.device.ID))
}

// A connected Mac may send a burst of frames and then a steady few per second; more closes the
// connection (FR-091). Results the relay asked for don't count.
//
// Validates: FR-091
func TestFrameFloodClosesTheConnection(t *testing.T) {
	e := setup(t, func(c *hub.Config) { c.FrameBurst, c.FrameInterval = 5, time.Hour })
	e.agent.NoHeartbeat = true
	c := e.dial()
	e.waitOnline(true)
	for range 20 { // answers to the relay's own calls are free, and so is their progress
		_, err := e.hub.Call(ctxT(t), e.device.ID, "battery_status", nil, time.Second, nil)
		require.NoError(t, err)
	}
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		for i := range 20 {
			_ = c.Send(context.Background(), &agentproto.Progress{ID: call.ID, Progress: float64(i)})
		}
		return &agentproto.Result{ID: call.ID, Content: []byte(`[]`)}
	}
	_, err := e.hub.Call(ctxT(t), e.device.ID, "slow", nil, 2*time.Second, func(*agentproto.Progress) {})
	require.NoError(t, err)
	for range 5 {
		require.NoError(t, c.Send(ctxT(t), &agentproto.StateUpdate{State: e.agent.State}))
	}
	time.Sleep(200 * time.Millisecond)
	assert.True(t, e.hub.Online(e.device.ID), "the burst is allowed")
	_ = c.Send(ctxT(t), &agentproto.StateUpdate{State: e.agent.State})
	code, err := c.Wait(ctxT(t))
	require.NoError(t, err)
	assert.Equal(t, agentproto.CloseProtocolViolation, code)
	e.waitOnline(false)
}

func TestFrameLimitDefaultsFitTheApp(t *testing.T) {
	// The app sends state every 15 s and on change; unasked results count too.
	e := setup(t, nil)
	e.agent.NoHeartbeat = true
	c := e.dial()
	for i := range 60 {
		require.NoError(t, c.Send(ctxT(t), &agentproto.Result{ID: "late_" + string(rune('a'+i%26)), Content: []byte(`[]`)}))
	}
	time.Sleep(300 * time.Millisecond)
	assert.True(t, e.hub.Online(e.device.ID), "60 at once is within the default burst")
	for range 30 {
		_ = c.Send(ctxT(t), &agentproto.Result{ID: "late", Content: []byte(`[]`)})
	}
	code, err := c.Wait(ctxT(t))
	require.NoError(t, err)
	assert.Equal(t, agentproto.CloseProtocolViolation, code, "unasked results are counted")
}

func TestOversizedToolListIsRefused(t *testing.T) {
	e := setup(t, nil)
	c := e.dial()
	tools := make([]*mcp.Tool, agentproto.MaxTools+1)
	for i := range tools {
		tools[i] = &mcp.Tool{Name: "t" + strings.Repeat("x", i), InputSchema: map[string]any{"type": "object"}}
	}
	require.NoError(t, c.Send(ctxT(t), &agentproto.ToolsUpdate{Tools: tools[:100]}))
	time.Sleep(100 * time.Millisecond)
	assert.True(t, e.hub.Online(e.device.ID))
	require.NoError(t, c.Send(ctxT(t), &agentproto.ToolsUpdate{Tools: tools}))
	code, err := c.Wait(ctxT(t))
	require.NoError(t, err)
	assert.Equal(t, agentproto.CloseProtocolViolation, code)
}

// The stored tool list is written when it changes, not with every state frame.
func TestToolsAreStoredOnlyWhenTheyChange(t *testing.T) {
	e := setup(t, nil)
	e.agent.NoHeartbeat = true
	c := e.dial()
	// The connect's own notice comes just after "online" is stored: count from after it.
	require.Eventually(t, func() bool {
		e.mu.Lock()
		defer e.mu.Unlock()
		return e.state().Online && len(e.toolsChanged) > 0
	}, 5*time.Second, 10*time.Millisecond)
	e.mu.Lock()
	notified := len(e.toolsChanged)
	e.mu.Unlock()

	// A marker in the stored list shows whether a later frame rewrote it.
	marked := e.state()
	marked.ToolsJSON = []byte(`[{"name":"marker","inputSchema":{"type":"object"}}]`)
	require.NoError(t, e.store.PutDeviceState(context.Background(), marked))

	s := e.agent.State
	s.BatteryPercent = 41
	require.NoError(t, c.Send(ctxT(t), &agentproto.StateUpdate{State: s}))
	require.NoError(t, c.Send(ctxT(t), &agentproto.ToolsUpdate{Tools: e.agent.Tools})) // the same list again
	s.BatteryPercent = 40
	require.NoError(t, c.Send(ctxT(t), &agentproto.StateUpdate{State: s}))
	require.Eventually(t, func() bool { return strings.Contains(string(e.state().StateJSON), `"battery_percent":40`) },
		5*time.Second, 10*time.Millisecond, "state is stored")
	assert.Contains(t, string(e.state().ToolsJSON), "marker", "an unchanged tool list is not written again")
	e.mu.Lock()
	assert.Len(t, e.toolsChanged, notified, "and nobody is told it changed")
	e.mu.Unlock()

	require.NoError(t, c.Send(ctxT(t), &agentproto.ToolsUpdate{Tools: []*mcp.Tool{}}))
	require.Eventually(t, func() bool { return string(e.state().ToolsJSON) == `[]` }, 5*time.Second, 10*time.Millisecond,
		"a changed list is")
	assert.True(t, e.state().Online)
}

// A slow database write for one Mac going offline must not stop the hub answering for others:
// the write happens outside the hub's lock.
func TestSlowStoreDoesNotBlockTheHub(t *testing.T) {
	e := setup(t, nil)
	e.agent.NoHeartbeat = true
	c := e.dial()
	require.Eventually(t, func() bool { return e.state().Online }, 5*time.Second, 10*time.Millisecond)

	// Another writer holds the database, so the next write waits (up to SQLite's busy timeout).
	db, err := sql.Open("sqlite", "file:"+e.dbPath+"?_pragma=busy_timeout(5000)")
	require.NoError(t, err)
	defer func() { _ = db.Close() }()
	conn, err := db.Conn(context.Background())
	require.NoError(t, err)
	_, err = conn.ExecContext(context.Background(), `BEGIN IMMEDIATE`)
	require.NoError(t, err)
	release := sync.OnceFunc(func() { _, _ = conn.ExecContext(context.Background(), `ROLLBACK`) })
	defer release()

	require.NoError(t, c.Close()) // the hub records it offline: that write now waits
	time.Sleep(300 * time.Millisecond)
	answered := make(chan struct{})
	go func() {
		e.hub.Online("dev_someone_else")
		_, _ = e.hub.Call(context.Background(), "dev_someone_else", "x", nil, time.Second, nil)
		close(answered)
	}()
	select {
	case <-answered:
	case <-time.After(2 * time.Second):
		t.Fatal("the hub was blocked behind a database write")
	}
	release()
	require.Eventually(t, func() bool { return !e.state().Online }, 10*time.Second, 20*time.Millisecond, "then recorded offline")
}

// A Claude request that is cancelled must not take the Mac's connection with it: the WebSocket
// library closes a connection whose write is cancelled, so writes ignore the request's
// cancellation and keep only their own timeout.
//
// Validates: FR-093
func TestCancelledRequestsKeepTheMacConnected(t *testing.T) {
	e := setup(t, nil)
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		if call.Tool == "hang" {
			return nil
		}
		return &agentproto.Result{ID: call.ID, Content: []byte(`[]`)}
	}
	c := e.dial()
	e.waitOnline(true)
	gone, cancel := context.WithCancel(context.Background())
	cancel()
	for range 40 {
		_, err := e.hub.Call(gone, e.device.ID, "hang", nil, 5*time.Second, nil)
		require.ErrorIs(t, err, context.Canceled, "the caller left; the Mac did not")
		require.NoError(t, e.hub.SendNotice(gone, e.device.ID, &agentproto.Notice{Kind: agentproto.NoticeClientAuthorized, Client: "Claude"}))
	}
	assert.True(t, e.hub.Online(e.device.ID))
	_, err := e.hub.Call(ctxT(t), e.device.ID, "ok", nil, 2*time.Second, nil)
	require.NoError(t, err, "the same connection still answers")
	assert.Len(t, c.Notices, 40, "every notice was delivered")
}
