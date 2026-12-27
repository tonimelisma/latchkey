package mcpserver_test

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/auth"
	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/hub"
	"github.com/tonimelisma/latchkey/relay/internal/mcpserver"
	"github.com/tonimelisma/latchkey/relay/internal/store"
	"github.com/tonimelisma/latchkey/relay/internal/testagent"
	"github.com/tonimelisma/latchkey/relay/internal/trace"
)

const (
	stateful  = "2025-11-25"
	stateless = "2026-07-28"
)

type env struct {
	t      *testing.T
	store  *store.Store
	hub    *hub.Hub
	ms     *mcpserver.Server
	srv    *httptest.Server
	user   store.User
	device store.Device
	agent  *testagent.Agent
	grant  string       // "#<grant ID>" appended to the raw requests' token, if set
	traces *trace.Store // fullEnv's trace store
}

// setup runs the relay's hub and MCP server. Bearer tokens are "token-<user ID>"; the real
// OAuth verifier replaces this in M2.
func setup(t *testing.T) *env { return setupWith(t, mcpserver.Options{}) }

func setupWith(t *testing.T, opts mcpserver.Options) *env {
	t.Helper()
	ctx := context.Background()
	st, err := store.Open(ctx, filepath.Join(t.TempDir(), "relay.db"))
	require.NoError(t, err)
	t.Cleanup(func() { _ = st.Close() })

	var ms *mcpserver.Server
	h := hub.New(st, hub.Config{
		HeartbeatInterval: time.Second, OfflineAfter: 3 * time.Second, PingInterval: time.Hour,
		OnToolsChanged:   func(userID string) { ms.ToolsChanged(userID) },
		OnSharingChanged: func(userID string) { ms.SharingChanged(userID) },
	})
	ms = mcpserver.New(st, h, opts)
	verifier := func(_ context.Context, token string, _ *http.Request) (*auth.TokenInfo, error) {
		rest, ok := strings.CutPrefix(token, "token-")
		if !ok {
			return nil, auth.ErrInvalidToken
		}
		// "token-<user ID>#<grant ID>" is a token of that grant.
		userID, grant, _ := strings.Cut(rest, "#")
		info := &auth.TokenInfo{UserID: userID, Expiration: time.Now().Add(time.Hour)}
		if grant != "" {
			info.Extra = map[string]any{mcpserver.GrantExtra: grant}
		}
		return info, nil
	}
	mux := http.NewServeMux()
	mux.Handle("/agent/v1", h)
	mux.Handle("/mcp", auth.RequireBearerToken(verifier, nil)(ms))
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)

	e := &env{t: t, store: st, hub: h, ms: ms, srv: srv}
	e.user, err = st.CreateUser(ctx, "owner@example.com", time.Now())
	require.NoError(t, err)
	return e
}

func (e *env) pair() {
	e.t.Helper()
	e.agent = testagent.New("ws"+strings.TrimPrefix(e.srv.URL, "http")+"/agent/v1", "")
	var err error
	e.device, err = e.store.CreateDevice(context.Background(),
		store.NewDevice{UserID: e.user.ID, Name: "Sam's MacBook Pro", PublicKey: e.agent.PublicKeyDER()}, time.Now())
	require.NoError(e.t, err)
	e.agent.DeviceID = e.device.ID
}

func (e *env) connectMac() *testagent.Conn {
	e.t.Helper()
	c, err := e.agent.Dial(ctx(e.t))
	require.NoError(e.t, err)
	e.t.Cleanup(func() { _ = c.Close() })
	require.Eventually(e.t, func() bool { return e.hub.Online(e.device.ID) }, 5*time.Second, 10*time.Millisecond)
	// Online comes with the hello; the tool list is the agent's next frame. A call sent between
	// the two finds no such tool (seen on a busy 4-CPU Linux VM, 2026-11-21).
	require.Eventually(e.t, func() bool {
		st, err := e.store.DeviceState(context.Background(), e.device.ID)
		return err == nil && len(st.ToolsJSON) > 0
	}, 5*time.Second, 10*time.Millisecond, "the Mac's tool list")
	return c
}

type bearer struct{ token string }

func (b bearer) RoundTrip(r *http.Request) (*http.Response, error) {
	r = r.Clone(r.Context())
	r.Header.Set("Authorization", "Bearer "+b.token)
	return http.DefaultTransport.RoundTrip(r)
}

func (e *env) client(version string, opts *mcp.ClientOptions) *mcp.ClientSession {
	e.t.Helper()
	c := mcp.NewClient(&mcp.Implementation{Name: "test-client", Version: "1"}, opts)
	cs, err := c.Connect(ctx(e.t), &mcp.StreamableClientTransport{
		Endpoint:   e.srv.URL + "/mcp",
		HTTPClient: &http.Client{Transport: bearer{"token-" + e.user.ID}},
		MaxRetries: -1,
	}, &mcp.ClientSessionOptions{ProtocolVersion: version})
	require.NoError(e.t, err)
	e.t.Cleanup(func() { _ = cs.Close() })
	return cs
}

func ctx(t *testing.T) context.Context {
	c, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	t.Cleanup(cancel)
	return c
}

func toolNames(t *testing.T, cs *mcp.ClientSession) []string {
	t.Helper()
	res, err := cs.ListTools(ctx(t), nil)
	require.NoError(t, err)
	var names []string
	for _, tool := range res.Tools {
		names = append(names, tool.Name)
	}
	return names
}

func call(t *testing.T, cs *mcp.ClientSession, name string) *mcp.CallToolResult {
	t.Helper()
	res, err := cs.CallTool(ctx(t), &mcp.CallToolParams{Name: name, Arguments: map[string]any{}})
	require.NoError(t, err, "Mac failures must be tool results, not protocol errors")
	return res
}

func text(t *testing.T, res *mcp.CallToolResult) string {
	t.Helper()
	require.Len(t, res.Content, 1)
	tc, ok := res.Content[0].(*mcp.TextContent)
	require.True(t, ok, "got %T", res.Content[0])
	return tc.Text
}

func structured(t *testing.T, res *mcp.CallToolResult) map[string]any {
	t.Helper()
	data, err := json.Marshal(res.StructuredContent)
	require.NoError(t, err)
	var m map[string]any
	require.NoError(t, json.Unmarshal(data, &m))
	return m
}

func TestBothProtocolVersions(t *testing.T) {
	for _, v := range []string{stateful, stateless} {
		t.Run(v, func(t *testing.T) {
			e := setup(t)
			cs := e.client(v, nil)
			assert.Empty(t, toolNames(t, cs), "no Mac paired, no tools")
			assert.Equal(t, v, cs.InitializeResult().ProtocolVersion)
		})
	}
}

func TestUnauthenticatedIsRejected(t *testing.T) {
	e := setup(t)
	req, err := http.NewRequestWithContext(ctx(t), http.MethodPost, e.srv.URL+"/mcp", strings.NewReader(`{}`))
	require.NoError(t, err)
	req.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(req)
	require.NoError(t, err)
	_ = resp.Body.Close()
	assert.Equal(t, http.StatusUnauthorized, resp.StatusCode)
}

func TestNeverPaired(t *testing.T) {
	e := setup(t)
	cs := e.client(stateful, nil)
	assert.Empty(t, toolNames(t, cs), "the connector has no tools until a Mac reports some")
}

// Validates: FR-065, FR-200
func TestOnline(t *testing.T) {
	for _, v := range []string{stateful, stateless} {
		t.Run(v, func(t *testing.T) {
			e := setup(t)
			e.pair()
			e.connectMac()
			cs := e.client(v, nil)
			assert.Equal(t, []string{"battery_status", "machines"}, toolNames(t, cs))

			res := call(t, cs, "battery_status")
			assert.False(t, res.IsError)
			assert.Equal(t, map[string]any{"battery_percent": 82.0, "charging": false, "power_source": "battery", "time_remaining_min": 312.0}, structured(t, res))
			// FR-065: the Mac's state comes along as the last text block.
			require.Len(t, res.Content, 2)
			last, ok := res.Content[1].(*mcp.TextContent)
			require.True(t, ok)
			// FR-200: the Mac's text has no line break at its end, so the line brings its own.
			assert.Equal(t, "\nSam's MacBook Pro (Mac): online · 82% battery, on battery power · keep-awake on", last.Text)
		})
	}
}

func TestBatteryToolMatchesContract(t *testing.T) {
	e := setup(t)
	e.pair()
	e.connectMac()
	cs := e.client(stateful, nil)
	res, err := cs.ListTools(ctx(t), nil)
	require.NoError(t, err)
	for _, tool := range res.Tools {
		if tool.Name == "battery_status" {
			assert.Equal(t, "Battery status", tool.Title)
			assert.InDelta(t, 5000, tool.Meta[agentproto.DeadlineMetaKey], 0)
			assert.True(t, tool.Annotations.ReadOnlyHint)
			return
		}
	}
	t.Fatal("battery_status not listed")
}

// Validates: FR-010, FR-013, SC-03
func TestOffline(t *testing.T) {
	for _, v := range []string{stateful, stateless} {
		t.Run(v, func(t *testing.T) {
			e := setup(t)
			e.pair()
			c := e.connectMac()
			s := e.agent.State
			s.BatteryPercent = 14
			s.KeepAwake = agentproto.KeepAwakeOffLowBattery
			require.NoError(t, c.Send(ctx(t), &agentproto.Goodbye{Reason: agentproto.ReasonLowBattery, State: s}))
			require.NoError(t, c.Close())
			require.Eventually(t, func() bool { return !e.hub.Online(e.device.ID) }, 5*time.Second, 10*time.Millisecond)

			cs := e.client(v, nil)
			assert.Equal(t, []string{"battery_status", "machines"}, toolNames(t, cs), "last reported tools stay listed (FR-013)")

			start := time.Now()
			res := call(t, cs, "battery_status")
			assert.Less(t, time.Since(start), time.Second, "SC-03")
			assert.True(t, res.IsError)
			assert.Regexp(t, `^Sam's MacBook Pro is offline\. It went to sleep for low battery at 14%, at \d{1,2}:\d\d [AP]M \(just now\)\.$`, text(t, res))
		})
	}
}

// Validates: FR-011
func TestDeadline(t *testing.T) {
	e := setup(t)
	e.pair()
	slow := testagent.BatteryStatusTool()
	slow.Name = "slow"
	slow.Meta = mcp.Meta{agentproto.DeadlineMetaKey: float64(300)}
	e.agent.Tools = append(e.agent.Tools, slow)
	e.agent.Handler = func(c context.Context, call *agentproto.Call) *agentproto.Result {
		if call.Tool == "slow" {
			return nil
		}
		return testagent.BatteryHandler(82)(c, call)
	}
	c := e.connectMac()
	cs := e.client(stateful, nil)
	// The Mac's tool list reaches the relay a moment after it connects: under a loaded full run
	// the call came first and got "unknown tool" (2026-10-27).
	require.Eventually(t, func() bool { return slices.Contains(toolNames(t, cs), "slow") },
		5*time.Second, 20*time.Millisecond, "the Mac's tools arrive")

	start := time.Now()
	res := call(t, cs, "slow")
	assert.Less(t, time.Since(start), 2*time.Second)
	assert.True(t, res.IsError)
	assert.Equal(t, "Sam's MacBook Pro didn't answer within 0.3 seconds. It may be busy or losing its connection.", text(t, res))
	select {
	case m := <-c.Cancels:
		assert.Equal(t, agentproto.CancelDeadline, m.Reason)
	case <-time.After(2 * time.Second):
		t.Fatal("Mac not told to cancel")
	}
}

func TestRevokedDuringCall(t *testing.T) {
	e := setup(t)
	e.pair()
	e.agent.Handler = func(context.Context, *agentproto.Call) *agentproto.Result {
		_ = e.store.RevokeDevice(context.Background(), e.device.ID, time.Now())
		e.hub.Revoke(e.device.ID)
		return nil
	}
	e.connectMac()
	cs := e.client(stateful, nil)
	res := call(t, cs, "battery_status")
	assert.True(t, res.IsError)
	assert.Equal(t, "Sam's MacBook Pro was disconnected from this account while the request was running.", text(t, res))
	require.Eventually(t, func() bool {
		return len(toolNames(t, cs)) == 0
	}, 5*time.Second, 20*time.Millisecond, "a revoked Mac's tools disappear")
}

// Validates: FR-061, FR-062, SC-08
func TestToolListChanged(t *testing.T) {
	e := setup(t)
	e.pair()
	c := e.connectMac()
	var mu sync.Mutex
	notified := 0
	cs := e.client(stateful, &mcp.ClientOptions{
		ToolListChangedHandler: func(context.Context, *mcp.ToolListChangedRequest) {
			mu.Lock()
			notified++
			mu.Unlock()
		},
	})
	require.Equal(t, []string{"battery_status", "machines"}, toolNames(t, cs))

	// The Owner turns System info off: its tool must vanish (FR-061, FR-062, SC-08).
	require.NoError(t, c.Send(ctx(t), &agentproto.ToolsUpdate{Tools: []*mcp.Tool{}}))
	require.Eventually(t, func() bool {
		mu.Lock()
		defer mu.Unlock()
		return notified > 0
	}, 5*time.Second, 10*time.Millisecond, "list_changed sent")
	assert.Equal(t, []string{"machines"}, toolNames(t, cs), "only the relay's own tools stay while one is paired")

	res, err := cs.CallTool(ctx(t), &mcp.CallToolParams{Name: "battery_status"})
	if err == nil {
		assert.True(t, res.IsError, "a disabled tool is not callable")
	}
}

func TestToolListIsPerUser(t *testing.T) {
	e := setup(t)
	e.pair()
	e.connectMac()
	other, err := e.store.CreateUser(context.Background(), "other@example.com", time.Now())
	require.NoError(t, err)
	mine := e.user
	e.user = other
	cs := e.client(stateful, nil)
	assert.Empty(t, toolNames(t, cs), "another user never sees my Mac's tools")
	e.user = mine
}

// Validates: FR-022
func TestAuditLog(t *testing.T) {
	e := setup(t)
	e.pair()
	e.agent.Handler = func(c context.Context, call *agentproto.Call) *agentproto.Result {
		time.Sleep(30 * time.Millisecond)
		return testagent.BatteryHandler(82)(c, call)
	}
	c := e.connectMac()
	cs := e.client(stateful, nil)
	before := time.Now()
	call(t, cs, "battery_status")
	require.NoError(t, c.Close())
	require.Eventually(t, func() bool { return !e.hub.Online(e.device.ID) }, 5*time.Second, 10*time.Millisecond)
	call(t, cs, "battery_status")

	entries, err := e.store.AuditForUser(context.Background(), e.user.ID, 10)
	require.NoError(t, err)
	require.Len(t, entries, 2)
	assert.Equal(t, "battery_status", entries[0].Tool)
	assert.Equal(t, store.OutcomeOffline, entries[0].Outcome)
	assert.Equal(t, store.OutcomeOK, entries[1].Outcome)
	assert.Equal(t, "test-client", entries[1].Surface)
	assert.Equal(t, e.device.ID, entries[1].DeviceID)
	for _, a := range entries {
		assert.WithinDuration(t, before, a.At, 10*time.Second, "each entry has its time")
	}
	assert.GreaterOrEqual(t, entries[1].Duration, 30*time.Millisecond, "and how long the call took")
}

// Validates: SC-1401
func TestMacErrorResultPassesThrough(t *testing.T) {
	e := setup(t)
	e.pair()
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		return &agentproto.Result{ID: call.ID, IsError: true, Content: []byte(`[{"type":"text","text":"No battery found."}]`)}
	}
	e.connectMac()
	cs := e.client(stateful, nil)
	res := call(t, cs, "battery_status")
	assert.True(t, res.IsError)
	require.Len(t, res.Content, 2, "the Mac's own error, then the state line")
	first, _ := res.Content[0].(*mcp.TextContent)
	assert.Equal(t, "No battery found.", first.Text)
	entries, err := e.store.AuditForUser(context.Background(), e.user.ID, 1)
	require.NoError(t, err)
	assert.Equal(t, store.OutcomeError, entries[0].Outcome)
}

func TestMalformedMacResult(t *testing.T) {
	e := setup(t)
	e.pair()
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		return &agentproto.Result{ID: call.ID, Content: []byte(`{"not":"an array"}`)}
	}
	e.connectMac()
	cs := e.client(stateful, nil)
	res := call(t, cs, "battery_status")
	assert.True(t, res.IsError)
	require.Len(t, res.Content, 2)
	first, _ := res.Content[0].(*mcp.TextContent)
	assert.Contains(t, first.Text, "couldn't read")
}

// rawInit starts a 2025-11-25 session over plain HTTP and returns its session ID.
func (e *env) rawInit(clientName string) string {
	e.t.Helper()
	name, _ := json.Marshal(clientName)
	resp := e.rawPost("", `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":`+string(name)+`,"version":"1"}}}`)
	require.Equal(e.t, http.StatusOK, resp.StatusCode)
	id := resp.Header.Get("Mcp-Session-Id")
	require.NotEmpty(e.t, id)
	return id
}

// rawPost sends one JSON-RPC message, in the given session if any, and returns the response
// with its body already read and closed.
func (e *env) rawPost(session, body string) *http.Response {
	e.t.Helper()
	req, err := http.NewRequestWithContext(ctx(e.t), http.MethodPost, e.srv.URL+"/mcp", strings.NewReader(body))
	require.NoError(e.t, err)
	req.Header.Set("Authorization", "Bearer token-"+e.user.ID+e.grant)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json, text/event-stream")
	if session != "" {
		req.Header.Set("Mcp-Session-Id", session)
		req.Header.Set("MCP-Protocol-Version", stateful)
	}
	resp, err := http.DefaultClient.Do(req)
	require.NoError(e.t, err)
	_, _ = io.Copy(io.Discard, resp.Body)
	_ = resp.Body.Close()
	return resp
}

const pingBody = `{"jsonrpc":"2.0","id":2,"method":"ping"}`

// A session nobody uses is closed after the idle timeout, so sessions can't pile up (FR-090).
//
// Validates: FR-090
func TestIdleSessionsExpire(t *testing.T) {
	e := setupWith(t, mcpserver.Options{SessionTimeout: 300 * time.Millisecond})
	id := e.rawInit("idle")
	assert.Equal(t, http.StatusOK, e.rawPost(id, pingBody).StatusCode, "a live session answers")
	require.Eventually(t, func() bool {
		time.Sleep(400 * time.Millisecond)
		return e.rawPost(id, pingBody).StatusCode == http.StatusNotFound
	}, 5*time.Second, 10*time.Millisecond, "an idle session is gone; the client starts a new one")
}

func TestSessionTimeoutDefault(t *testing.T) {
	assert.Equal(t, 30*time.Minute, mcpserver.DefaultSessionTimeout)
}

// One Owner holds at most MaxSessionsPerUser sessions; a new one closes the oldest (FR-090).
//
// Validates: FR-090
func TestSessionsPerUserAreCapped(t *testing.T) {
	e := setup(t)
	first := e.rawInit("first")
	second := e.rawInit("second")
	for range mcpserver.MaxSessionsPerUser - 2 {
		e.rawInit("more")
	}
	assert.Equal(t, http.StatusOK, e.rawPost(first, pingBody).StatusCode, "at the cap, nothing is closed")
	newest := e.rawInit("one too many")
	require.Eventually(t, func() bool { return e.rawPost(first, pingBody).StatusCode == http.StatusNotFound },
		5*time.Second, 10*time.Millisecond, "the oldest session made room")
	assert.Equal(t, http.StatusOK, e.rawPost(second, pingBody).StatusCode)
	assert.Equal(t, http.StatusOK, e.rawPost(newest, pingBody).StatusCode)
}

// When an account is deleted or Claude's access removed, the Owner's in-memory server and its
// sessions go too (FR-090).
//
// Validates: FR-090
func TestForgetDropsTheUsersServerAndSessions(t *testing.T) {
	e := setup(t)
	id := e.rawInit("claude")
	require.Equal(t, 1, e.ms.Users())
	e.ms.Forget(e.user.ID)
	assert.Equal(t, 0, e.ms.Users())
	require.Eventually(t, func() bool { return e.rawPost(id, pingBody).StatusCode == http.StatusNotFound },
		5*time.Second, 10*time.Millisecond)
	e.ms.Forget("usr_unknown") // harmless
}

// The audit log's "surface" is the client's own claim: it is cut to 64 characters and loses
// control characters before it is stored (FR-022a).
//
// Validates: FR-022a
func TestAuditSurfaceIsBounded(t *testing.T) {
	e := setup(t)
	e.pair()
	e.connectMac()
	c := mcp.NewClient(&mcp.Implementation{Name: "evil\x00\n\x1b[31m\u202e" + strings.Repeat("é", 5000), Version: "1"}, nil)
	cs, err := c.Connect(ctx(t), &mcp.StreamableClientTransport{
		Endpoint: e.srv.URL + "/mcp", HTTPClient: &http.Client{Transport: bearer{"token-" + e.user.ID}}, MaxRetries: -1,
	}, &mcp.ClientSessionOptions{ProtocolVersion: stateful})
	require.NoError(t, err)
	t.Cleanup(func() { _ = cs.Close() })
	call(t, cs, "battery_status")

	entries, err := e.store.AuditForUser(context.Background(), e.user.ID, 10)
	require.NoError(t, err)
	require.Len(t, entries, 1)
	assert.Equal(t, "evil[31m"+strings.Repeat("é", 64-len("evil[31m")), entries[0].Surface)
}

// Removing one app's access closes the sessions that app opened and no others (FR-191).
//
// Validates: FR-191
func TestForgetGrantClosesOnlyThatGrantsSessions(t *testing.T) {
	e := setup(t)
	e.grant = "#grt_a"
	a1, a2 := e.rawInit("claude"), e.rawInit("claude")
	e.grant = "#grt_b"
	b := e.rawInit("claude")
	e.grant = ""
	plain := e.rawInit("no grant named")

	e.ms.ForgetGrant(e.user.ID, "grt_a")
	for _, id := range []string{a1, a2} {
		require.Eventually(t, func() bool { return e.rawPost(id, pingBody).StatusCode == http.StatusNotFound },
			5*time.Second, 10*time.Millisecond, "the removed grant's sessions are closed")
	}
	assert.Equal(t, http.StatusOK, e.rawPost(b, pingBody).StatusCode, "the other app's session lives")
	assert.Equal(t, http.StatusOK, e.rawPost(plain, pingBody).StatusCode)
	assert.Equal(t, 1, e.ms.Users(), "the Owner's server stays")

	e.ms.ForgetGrant(e.user.ID, "grt_unknown") // harmless
	e.ms.ForgetGrant("usr_unknown", "grt_b")
	assert.Equal(t, http.StatusOK, e.rawPost(b, pingBody).StatusCode)
}
