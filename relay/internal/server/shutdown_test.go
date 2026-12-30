package server

import (
	"context"
	"net/http"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/testagent"
)

// Regression: the relay restarted (new settings applied) while a
// shell_run was running on the Mac, and the call failed with "lost its connection while the
// request was running", because the relay dropped its Macs before it stopped taking requests.
// A restart stops taking new requests first, lets the running calls be answered, and only then
// disconnects the Macs (spec 001 FR-014a).
//
// Validates: FR-014a
func TestShutdownLetsRunningCallsFinish(t *testing.T) {
	h := newHarness(t, nil)
	o := h.owner("owner@example.com")
	a := o.mac()
	started := make(chan struct{})
	battery := testagent.BatteryHandler(82)
	a.Handler = func(ctx context.Context, call *agentproto.Call) *agentproto.Result {
		close(started)
		time.Sleep(400 * time.Millisecond) // the call is still running when the relay is told to stop
		return battery(ctx, call)
	}
	h.dial(a)
	client := h.registerClient(claudeCallback)
	access, _ := o.approve(client, claudeCallback)
	c := mcp.NewClient(&mcp.Implementation{Name: "claude-ai", Version: "1"}, nil)
	cs, err := c.Connect(tctx(t), &mcp.StreamableClientTransport{
		Endpoint: h.base + "/mcp", HTTPClient: &http.Client{Transport: bearerTransport{access}}, MaxRetries: -1,
	}, &mcp.ClientSessionOptions{ProtocolVersion: "2026-07-28"})
	require.NoError(t, err)
	t.Cleanup(func() { _ = cs.Close() })

	type answer struct {
		res *mcp.CallToolResult
		err error
	}
	got := make(chan answer, 1)
	go func() {
		res, err := cs.CallTool(tctx(t), &mcp.CallToolParams{Name: "battery_status", Arguments: map[string]any{}})
		got <- answer{res, err}
	}()
	<-started
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	stopped := make(chan error, 1)
	go func() { stopped <- h.relay.Shutdown(ctx, h.srv.Config) }()
	fresh := &http.Client{Transport: &http.Transport{DisableKeepAlives: true}, Timeout: time.Second}
	require.Eventually(t, func() bool {
		req, err := http.NewRequestWithContext(tctx(t), http.MethodGet, h.base+"/healthz", http.NoBody)
		require.NoError(t, err)
		resp, err := fresh.Do(req)
		if err == nil {
			_ = resp.Body.Close()
		}
		return err != nil
	}, 300*time.Millisecond, 5*time.Millisecond, "new requests are refused at once, while the call still runs")
	require.NoError(t, <-stopped)
	ans := <-got
	require.NoError(t, ans.err)
	assert.False(t, ans.res.IsError, "the running call got the Mac's answer: %v", ans.res.Content)
	assert.False(t, h.relay.Hub.Online(a.DeviceID), "the Macs are disconnected at the end")
}

// A restart waits seconds for the running calls, and a command's wait can last minutes: the relay asks for the answer
// that is there, instead of cutting the call off.
//
// Validates: FR-014c
func TestShutdownAsksForTheAnswersOfCallsThatWait(t *testing.T) {
	h := newHarness(t, nil)
	o := h.owner("owner@example.com")
	a := o.mac()
	a.Features = []string{agentproto.FeatureWrapUp}
	started, wrap := make(chan struct{}), make(chan struct{})
	battery := testagent.BatteryHandler(82)
	a.Handler = func(ctx context.Context, call *agentproto.Call) *agentproto.Result {
		close(started)
		select {
		case <-wrap:
		case <-time.After(20 * time.Second):
		}
		return battery(ctx, call)
	}
	conn := h.dial(a)
	go func() { <-conn.WrapUps; close(wrap) }()
	got := make(chan error, 1)
	go func() {
		_, err := h.relay.Hub.Call(tctx(t), a.DeviceID, "battery_status", nil, 30*time.Second, nil)
		got <- err
	}()
	<-started
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	require.NoError(t, h.relay.Shutdown(ctx, h.srv.Config))
	require.NoError(t, <-got)
}
