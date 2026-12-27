package mcpserver_test

import (
	"bytes"
	"context"
	"log/slog"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/mcpserver"
	"github.com/tonimelisma/latchkey/relay/internal/store"
)

type lockedBuffer struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (l *lockedBuffer) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.b.Write(p)
}

func (l *lockedBuffer) String() string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.b.String()
}

// FR-632: the id the Mac gets is the id in the audit, for every outcome, and never repeats.
//
// Validates: FR-632, FR-637
func TestAuditCarriesTheCallID(t *testing.T) {
	e := setup(t)
	e.pair()
	c := e.connectMac()
	cs := e.client(stateful, nil)
	call(t, cs, "battery_status")
	sent := <-c.Calls

	entries, err := e.store.AuditForUser(context.Background(), e.user.ID, 10)
	require.NoError(t, err)
	require.Len(t, entries, 1)
	assert.Equal(t, sent.ID, entries[0].CallID)
	// FR-637: the call names the Claude app exactly as the audit does.
	assert.Equal(t, "test-client", sent.Client)
	assert.Equal(t, entries[0].Surface, sent.Client)

	require.NoError(t, c.Close())
	require.Eventually(t, func() bool { return !e.hub.Online(e.device.ID) }, 5*time.Second, 10*time.Millisecond)
	call(t, cs, "battery_status") // offline: never reached the Mac, recorded all the same
	entries, err = e.store.AuditForUser(context.Background(), e.user.ID, 10)
	require.NoError(t, err)
	require.Len(t, entries, 2)
	assert.Equal(t, store.OutcomeOffline, entries[0].Outcome)
	assert.True(t, strings.HasPrefix(entries[0].CallID, "call_"))
	assert.NotEqual(t, entries[0].CallID, entries[1].CallID)
}

// FR-022b: the audit row is written before the call is sent to the machine, so a relay that
// stops while a machine runs a call still has it. Once the machine is known to have the call it
// is an error, not offline (FR-022d), until the answer sets its outcome and duration.
//
// Validates: FR-022b
func TestAuditRowIsWrittenBeforeTheCallIsSent(t *testing.T) {
	e := setup(t)
	e.pair()
	release := make(chan struct{})
	e.agent.Handler = func(ctx context.Context, _ *agentproto.Call) *agentproto.Result {
		select {
		case <-release:
		case <-ctx.Done():
		}
		return nil
	}
	c := e.connectMac()
	cs := e.client(stateful, nil)
	done := make(chan struct{})
	go func() {
		defer close(done)
		_, _ = cs.CallTool(context.Background(), &mcp.CallToolParams{Name: "battery_status"})
	}()
	var sent *agentproto.Call
	select {
	case sent = <-c.Calls:
	case <-time.After(10 * time.Second):
		t.Fatal("the call never reached the Mac")
	}
	entries, err := e.store.AuditForUser(context.Background(), e.user.ID, 10)
	require.NoError(t, err)
	require.Len(t, entries, 1, "the row exists while the machine is still running the call")
	assert.Equal(t, sent.ID, entries[0].CallID)
	assert.Equal(t, e.device.ID, entries[0].DeviceID)
	require.Eventually(t, func() bool {
		entries, err := e.store.AuditForUser(context.Background(), e.user.ID, 10)
		return err == nil && len(entries) == 1 && entries[0].Outcome == store.OutcomeError && entries[0].Seq == 0
	}, 2*time.Second, 5*time.Millisecond, "a call the machine has, with no answer yet, reads as an error")

	close(release)
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		t.Fatal("the call didn't return")
	}
	entries, err = e.store.AuditForUser(context.Background(), e.user.ID, 10)
	require.NoError(t, err)
	require.Len(t, entries, 1, "the answer updates the row; it doesn't add one")
	assert.Equal(t, sent.ID, entries[0].CallID)
}

// A call whose client goes away is audited too: the write doesn't share the request's end.
func TestCancelledCallIsAudited(t *testing.T) {
	e := setup(t)
	e.pair()
	started := make(chan struct{})
	e.agent.Handler = func(ctx context.Context, _ *agentproto.Call) *agentproto.Result {
		close(started)
		<-ctx.Done()
		return nil
	}
	e.connectMac()
	cs := e.client(stateful, nil)
	cctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		_, _ = cs.CallTool(cctx, &mcp.CallToolParams{Name: "battery_status"})
	}()
	// Bounded waits: under load (a 4-CPU cloud VM building in the background) a wait without a
	// deadline hung the package for its whole 10 minutes instead of failing.
	select {
	case <-started:
	case <-done:
		t.Fatal("the call ended before it reached the Mac")
	case <-time.After(10 * time.Second):
		t.Fatal("the call never reached the Mac")
	}
	cancel()
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		t.Fatal("the cancelled call didn't return")
	}
	require.Eventually(t, func() bool {
		entries, err := e.store.AuditForUser(context.Background(), e.user.ID, 10)
		return err == nil && len(entries) == 1 && entries[0].Outcome == store.OutcomeError && entries[0].CallID != ""
	}, 5*time.Second, 10*time.Millisecond)
}

// FR-635: no line per request from the MCP SDK; its warnings and errors still come through.
//
// Validates: FR-635
func TestNoLinePerRequest(t *testing.T) {
	out := &lockedBuffer{}
	e := setupWith(t, mcpserver.Options{Logger: slog.New(slog.NewTextHandler(out, &slog.HandlerOptions{Level: slog.LevelDebug}))})
	e.pair()
	e.connectMac()
	for range 3 {
		cs := e.client(stateful, nil)
		call(t, cs, "battery_status")
		require.NoError(t, cs.Close())
	}
	sl := e.client(stateless, nil)
	call(t, sl, "battery_status")
	assert.NotContains(t, out.String(), "session connected")
	assert.NotContains(t, out.String(), "server connecting")
	assert.NotContains(t, out.String(), "level=INFO", out.String())
	assert.NotContains(t, out.String(), "level=DEBUG", out.String())
}

// A machine that confirms the calls it gets, and whose connection is dead without the relay
// knowing yet (the network went away, 2026-12-09), never gets the call: the audit says offline,
// so the machine's check doesn't report a call it never had as missing from its log. Both ways
// the relay gives up: the connection ends, or the call's deadline passes first.
//
// Validates: FR-022d
func TestACallTheMachineNeverGotIsOffline(t *testing.T) {
	for name, deadline := range map[string]time.Duration{"disconnected": 10 * time.Second, "timed out": 300 * time.Millisecond} {
		t.Run(name, func(t *testing.T) {
			e := setup(t)
			e.pair()
			e.agent.Features = []string{"received"}
			e.agent.Tools[0].Meta = mcp.Meta{agentproto.DeadlineMetaKey: float64(deadline.Milliseconds())}
			c := e.connectMac()
			cs := e.client(stateful, nil)
			c.Freeze()
			res, err := cs.CallTool(ctx(t), &mcp.CallToolParams{Name: "battery_status"})
			require.NoError(t, err)
			require.True(t, res.IsError)
			entries, err := e.store.AuditForUser(context.Background(), e.user.ID, 10)
			require.NoError(t, err)
			require.Len(t, entries, 1)
			assert.Equal(t, store.OutcomeOffline, entries[0].Outcome)
			assert.NotZero(t, entries[0].Seq, "the row is final")
		})
	}
}

// A call the machine confirmed is one its log must show, however it ended: were it offline in
// the audit, a machine's log that lost the call would go unnoticed.
//
// Validates: FR-022d
func TestACallTheMachineConfirmedIsExpectedInItsLog(t *testing.T) {
	for want, deadline := range map[string]time.Duration{
		store.OutcomeError: 10 * time.Second, store.OutcomeTimeout: 300 * time.Millisecond,
	} {
		t.Run(want, func(t *testing.T) {
			e := setup(t)
			e.pair()
			e.agent.Features = []string{agentproto.FeatureReceived}
			e.agent.Tools[0].Meta = mcp.Meta{agentproto.DeadlineMetaKey: float64(deadline.Milliseconds())}
			e.agent.Handler = nil // it gets the call, confirms it, and never answers
			c := e.connectMac()
			cs := e.client(stateful, nil)
			go func() {
				<-c.Calls // confirmed before it is put here
				c.Freeze()
			}()
			res, err := cs.CallTool(ctx(t), &mcp.CallToolParams{Name: "battery_status"})
			require.NoError(t, err)
			require.True(t, res.IsError)
			entries, err := e.store.AuditForUser(context.Background(), e.user.ID, 10)
			require.NoError(t, err)
			require.Len(t, entries, 1)
			assert.Equal(t, want, entries[0].Outcome)
		})
	}
}

// A client that cancels a call at once doesn't make it offline in the audit: the machine may have
// it and run it, and the audit of a call that ran can't say it never got there.
//
// Validates: FR-022d
func TestCancellingACallDoesNotHideIt(t *testing.T) {
	e := setup(t)
	e.pair()
	e.agent.Features = []string{agentproto.FeatureReceived}
	e.agent.ConfirmAfter = 300 * time.Millisecond
	e.agent.Handler = nil
	c := e.connectMac()
	cs := e.client(stateful, nil)
	cctx, cancel := context.WithCancel(context.Background())
	go func() { _, _ = cs.CallTool(cctx, &mcp.CallToolParams{Name: "battery_status"}) }()
	select {
	case <-c.Calls:
	case <-time.After(10 * time.Second):
		t.Fatal("the call never reached the Mac")
	}
	cancel()
	select {
	case <-c.Cancels: // at once: the machine stops what it can
	case <-time.After(250 * time.Millisecond):
		t.Error("the machine wasn't told of the cancel")
	}
	var last store.AuditEntry
	require.Eventually(t, func() bool {
		entries, err := e.store.AuditForUser(context.Background(), e.user.ID, 10)
		if err != nil || len(entries) != 1 {
			return false
		}
		last = entries[0]
		return last.Seq != 0
	}, 5*time.Second, 10*time.Millisecond, "the row is final")
	assert.Equal(t, store.OutcomeError, last.Outcome)
}

// A client of the protocol without sessions stops a call by closing its request; the machine must
// be told at once, or a shell command or browser step goes on until its own limit (a problem
// report of 2026-12-26).
//
// Validates: FR-093a
func TestClosingAStatelessRequestCancelsTheCall(t *testing.T) {
	e := setup(t)
	e.pair()
	e.agent.Handler = nil
	c := e.connectMac()
	cs := e.client(stateless, nil)
	cctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() { _, _ = cs.CallTool(cctx, &mcp.CallToolParams{Name: "battery_status"}) }()
	select {
	case <-c.Calls:
	case <-time.After(10 * time.Second):
		t.Fatal("the call never reached the Mac")
	}
	cancel()
	select {
	case m := <-c.Cancels:
		assert.Equal(t, agentproto.CancelClientCancelled, m.Reason)
	case <-time.After(3 * time.Second):
		t.Error("the machine wasn't told of the cancel")
	}
}
