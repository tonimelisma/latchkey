package hub_test

import (
	"bytes"
	"context"
	"log/slog"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/hub"
)

type logBuffer struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (l *logBuffer) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.b.Write(p)
}

func (l *logBuffer) lines(msg string) []string {
	l.mu.Lock()
	defer l.mu.Unlock()
	var out []string
	for line := range strings.SplitSeq(l.b.String(), "\n") {
		if strings.Contains(line, `msg="`+msg) {
			out = append(out, line)
		}
	}
	return out
}

func logged(t *testing.T) (*logBuffer, func(*hub.Config)) {
	t.Helper()
	logs := &logBuffer{}
	return logs, func(c *hub.Config) { c.Logger = slog.New(slog.NewTextHandler(logs, nil)) }
}

// In real use a click Claude was told had timed out had happened, and a page opened after the
// deadline was never closed (2026-11-29): an answer that comes after the deadline is logged
// (call id, tool, how late, size) and passed to the caller, who keeps it as the call's outcome.
// Validates: FR-1458
func TestLateAnswerIsLoggedAndPassedOn(t *testing.T) {
	logs, tweak := logged(t)
	e := setup(t, tweak)
	release := make(chan struct{})
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		<-release // ignores the cancel, as a click already under way does
		return &agentproto.Result{ID: call.ID, Content: []byte(`[{"type":"text","text":"Clicked e12"}]`)}
	}
	e.dial()
	got := make(chan hub.LateAnswer, 1)
	_, _, err := e.hub.CallWithID(ctxT(t), e.device.ID, "call_LATE0000000000000000000", "browser_act", nil, 200*time.Millisecond,
		hub.CallOptions{Late: func(l hub.LateAnswer) { got <- l }})
	require.ErrorIs(t, err, hub.ErrTimeout)
	time.Sleep(150 * time.Millisecond)
	close(release)

	select {
	case l := <-got:
		assert.Contains(t, string(l.Result.Content), "Clicked e12")
		assert.GreaterOrEqual(t, l.Late, 100*time.Millisecond, "how late")
		assert.Positive(t, l.Delivery.Bytes)
	case <-time.After(3 * time.Second):
		t.Fatal("the late answer wasn't passed on")
	}
	require.Eventually(t, func() bool { return len(logs.lines("late answer")) == 1 }, 2*time.Second, 10*time.Millisecond)
	line := logs.lines("late answer")[0]
	for _, want := range []string{"call=call_LATE0000000000000000000", "tool=browser_act", "late_ms=", "bytes=", "user=" + e.user.ID} {
		assert.Contains(t, line, want)
	}
	assert.True(t, e.hub.Online(e.device.ID), "a late result is not a protocol violation")
}

// Eight image reads of about 400 KB took 10 to 411 ms on the Mac and 3 to 5.8 s at the relay
// (2026-11-29): each answer says how large its frame was and how long it took to arrive.
// Validates: FR-1459
func TestAnswerSaysHowItArrived(t *testing.T) {
	e := setup(t, nil)
	big := `[{"type":"image","mimeType":"image/png","data":"` + strings.Repeat("A", 400_000) + `"}]`
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		return &agentproto.Result{ID: call.ID, Content: []byte(big)}
	}
	e.dial()
	res, d, err := e.hub.CallWithID(ctxT(t), e.device.ID, agentproto.NewCallID(), "files_read", nil, 5*time.Second, hub.CallOptions{})
	require.NoError(t, err)
	assert.Len(t, res.Content, len(big))
	assert.Greater(t, d.Bytes, 400_000, "the frame's size")
	assert.GreaterOrEqual(t, d.TransferMS, int64(0))
}

// On 2026-11-29 the Mac gave up on handshakes after about 12 s while the relay registered those
// connections 25 to 35 s after they started, and nothing said where the time went. Each
// connection logs, for its account, when its request arrived and how long after that it was
// upgraded, its hello came, its welcome went out, and it was registered.
// Validates: FR-220
func TestConnectionLogsItsHandshakeSteps(t *testing.T) {
	logs, tweak := logged(t)
	e := setup(t, tweak)
	e.dial()
	require.Eventually(t, func() bool { return len(logs.lines("machine connection")) == 1 }, 2*time.Second, 10*time.Millisecond)
	line := logs.lines("machine connection")[0]
	for _, want := range []string{"user=" + e.user.ID, "device=" + e.device.ID, "arrived=", "upgraded_ms=", "hello_ms=", "welcome_ms=", "registered_ms="} {
		assert.Contains(t, line, want)
	}
}

// A handshake that never finishes says how far it got.
// Validates: FR-220
func TestAHandshakeWithoutHelloLogsHowFarItGot(t *testing.T) {
	logs, tweak := logged(t)
	e := setup(t, func(c *hub.Config) { tweak(c); c.HandshakeTimeout = 200 * time.Millisecond })
	e.agent.SkipHello = true
	_, _ = e.agent.Dial(ctxT(t))
	require.Eventually(t, func() bool { return len(logs.lines("machine connection")) == 1 }, 3*time.Second, 10*time.Millisecond)
	line := logs.lines("machine connection")[0]
	assert.Contains(t, line, "failed=")
	assert.Contains(t, line, "upgraded_ms=")
	assert.NotContains(t, line, "welcome_ms=")
}

// Review of 2026-11-29: a panic in the code a late answer is passed to ran on a goroutine of its
// own, where nothing recovered it, and would have ended the relay. It is logged, and the relay
// and the machine's connection go on.
// Validates: FR-1458
func TestAPanicWithALateAnswerDoesNotEndTheRelay(t *testing.T) {
	logs, tweak := logged(t)
	e := setup(t, tweak)
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		time.Sleep(300 * time.Millisecond)
		return &agentproto.Result{ID: call.ID, Content: []byte(`[]`)}
	}
	e.dial()
	_, _, err := e.hub.CallWithID(ctxT(t), e.device.ID, agentproto.NewCallID(), "browser_act", nil, 50*time.Millisecond,
		hub.CallOptions{Late: func(hub.LateAnswer) { panic("a bug in the caller") }})
	require.ErrorIs(t, err, hub.ErrTimeout)
	require.Eventually(t, func() bool { return len(logs.lines("late answer: passing it on failed")) == 1 }, 3*time.Second, 10*time.Millisecond)
	assert.True(t, e.hub.Online(e.device.ID))
}

// Review of 2026-11-29: an answer that came as its call's deadline passed could be taken from
// the waiting calls, then put where nobody read it once the call had timed out. Every answer is
// either the call's result or passed on as a late one.
// Validates: FR-1458
func TestAnAnswerAtTheDeadlineIsNeverLost(t *testing.T) {
	e := setup(t, nil)
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		time.Sleep(20 * time.Millisecond)
		return &agentproto.Result{ID: call.ID, Content: []byte(`[]`)}
	}
	c := e.dial()
	go func() { // the stand-in keeps every call and cancel in a channel of 100
		for {
			select {
			case <-c.Calls:
			case <-c.Cancels:
			case <-ctxT(t).Done():
				return
			}
		}
	}()
	for range 100 {
		late := make(chan struct{}, 1)
		_, _, err := e.hub.CallWithID(ctxT(t), e.device.ID, agentproto.NewCallID(), "browser_act", nil, 20*time.Millisecond,
			hub.CallOptions{Late: func(hub.LateAnswer) { late <- struct{}{} }})
		if err == nil {
			continue
		}
		require.ErrorIs(t, err, hub.ErrTimeout)
		select {
		case <-late:
		case <-time.After(2 * time.Second):
			t.Fatal("an answer that came at the deadline was lost")
		}
	}
}

// Security review of this change (2026-11-29): only a timed-out call's one answer is free of
// the frame allowance; its progress, which nothing waits for any more, counts, so a machine
// can't send frames without limit under a late call's id.
// Validates: FR-1458
func TestALateCallsProgressCountsAgainstTheAllowance(t *testing.T) {
	e := setup(t, func(c *hub.Config) { c.FrameBurst, c.FrameInterval = 5, time.Hour })
	e.agent.NoHeartbeat = true
	release := make(chan struct{})
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		<-release
		return &agentproto.Result{ID: call.ID, Content: []byte(`[]`)}
	}
	c := e.dial()
	id := agentproto.NewCallID()
	_, _, err := e.hub.CallWithID(ctxT(t), e.device.ID, id, "slow", nil, 50*time.Millisecond, hub.CallOptions{})
	require.ErrorIs(t, err, hub.ErrTimeout)
	for i := range 10 {
		_ = c.Send(ctxT(t), &agentproto.Progress{ID: id, Progress: float64(i)})
	}
	code, err := c.Wait(ctxT(t))
	require.NoError(t, err)
	assert.Equal(t, agentproto.CloseProtocolViolation, code, "too many messages")
	close(release)
}
