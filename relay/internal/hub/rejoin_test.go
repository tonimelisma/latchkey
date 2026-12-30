package hub_test

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/hub"
	"github.com/tonimelisma/latchkey/relay/internal/store"
)

func rejoining(c *hub.Config) { c.RejoinWindow, c.RejoinWait = time.Minute, 5*time.Second }

// wasConnected stores the device as the relay's last run left it when it stopped.
func (e *env) wasConnected(lastSeen time.Time, reason string) {
	e.t.Helper()
	require.NoError(e.t, e.store.PutDeviceState(ctxT(e.t), store.DeviceState{
		DeviceID: e.device.ID, ConnectedAt: lastSeen.Add(-time.Hour), LastSeenAt: lastSeen, OfflineReason: reason,
	}))
}

// After a relay restarts for an update a machine takes a while to be back, and calls in
// between were told the machine was offline.
//
// Validates: FR-014b
func TestACallRightAfterTheStartWaitsForItsMachine(t *testing.T) {
	e := setup(t, rejoining)
	e.wasConnected(time.Now().Add(-time.Minute), "")
	go func() {
		time.Sleep(300 * time.Millisecond)
		c, err := e.agent.Dial(ctxT(t))
		if err == nil {
			t.Cleanup(func() { _ = c.Close() })
		}
	}()
	res, err := e.hub.Call(ctxT(t), e.device.ID, "battery_status", json.RawMessage(`{}`), 2*time.Second, nil)
	require.NoError(t, err)
	assert.False(t, res.IsError)
}

// A machine that doesn't come back is offline once the wait ends.
//
// Validates: FR-014b
func TestTheWaitAfterTheStartEnds(t *testing.T) {
	e := setup(t, func(c *hub.Config) { c.RejoinWindow, c.RejoinWait = time.Minute, 300*time.Millisecond })
	e.wasConnected(time.Now().Add(-time.Minute), "")
	start := time.Now()
	_, err := e.hub.Call(ctxT(t), e.device.ID, "battery_status", nil, time.Second, nil)
	require.ErrorIs(t, err, hub.ErrOffline)
	assert.GreaterOrEqual(t, time.Since(start), 300*time.Millisecond)
	assert.Less(t, time.Since(start), 2*time.Second)
}

// No wait for a machine that said goodbye, one not seen lately, or once the start is past.
//
// Validates: FR-014b
func TestNoWaitForAMachineThatIsReallyAway(t *testing.T) {
	for name, tt := range map[string]struct {
		tweak    func(*hub.Config)
		lastSeen time.Duration
		reason   string
	}{
		"said goodbye":    {rejoining, time.Minute, "sleep"},
		"not seen lately": {rejoining, time.Hour, ""},
		"long after the start": {func(c *hub.Config) {
			c.RejoinWindow, c.RejoinWait = time.Nanosecond, 5*time.Second
		}, time.Minute, ""},
	} {
		t.Run(name, func(t *testing.T) {
			e := setup(t, tt.tweak)
			e.wasConnected(time.Now().Add(-tt.lastSeen), tt.reason)
			start := time.Now()
			_, err := e.hub.Call(ctxT(t), e.device.ID, "battery_status", nil, time.Second, nil)
			require.ErrorIs(t, err, hub.ErrOffline)
			assert.Less(t, time.Since(start), time.Second)
		})
	}
}

func (e *env) goodbye(c interface {
	Send(context.Context, agentproto.Message) error
}, reason string,
) {
	e.t.Helper()
	require.NoError(e.t, c.Send(ctxT(e.t), &agentproto.Goodbye{Reason: reason, State: e.agent.State}))
}

// back connects the machine again after d, as its new version.
func (e *env) back(d time.Duration) {
	go func() {
		time.Sleep(d)
		if c, err := e.agent.Dial(ctxT(e.t)); err == nil {
			e.t.Cleanup(func() { _ = c.Close() })
		}
	}()
}

// A machine that restarted for its own update was told of as stopped, and a call in those seconds failed.
//
// Validates: FR-014d
func TestACallWaitsForAMachineThatRestartsForAnUpdate(t *testing.T) {
	e := setup(t, nil)
	c := e.dial()
	e.goodbye(c, agentproto.ReasonUpdating)
	require.NoError(t, c.Close())
	require.Eventually(t, func() bool { return !e.hub.Online(e.device.ID) }, time.Second, 5*time.Millisecond)
	e.back(300 * time.Millisecond)
	res, err := e.hub.Call(ctxT(t), e.device.ID, "battery_status", json.RawMessage(`{}`), 2*time.Second, nil)
	require.NoError(t, err)
	assert.False(t, res.IsError)
}

// Between its goodbye and its end the machine answers the calls it has. A new one waits for the new version.
//
// Validates: FR-014d
func TestAMachineAboutToUpdateFinishesItsCallsAndGetsNoNewOnes(t *testing.T) {
	e := setup(t, nil)
	e.agent.Features = []string{agentproto.FeatureReceived}
	slow := make(chan struct{})
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		if call.Tool == "slow" {
			<-slow
		}
		return &agentproto.Result{ID: call.ID, Content: json.RawMessage(`[]`)}
	}
	c := e.dial()
	first, second := make(chan error, 1), make(chan error, 1)
	go func() {
		_, err := e.hub.Call(ctxT(t), e.device.ID, "slow", nil, 5*time.Second, nil)
		first <- err
	}()
	require.Equal(t, "slow", (<-c.Calls).Tool)
	time.Sleep(50 * time.Millisecond) // its received is there
	e.goodbye(c, agentproto.ReasonUpdating)
	time.Sleep(50 * time.Millisecond)
	go func() {
		_, err := e.hub.Call(ctxT(t), e.device.ID, "new", nil, 5*time.Second, nil)
		second <- err
	}()
	time.Sleep(100 * time.Millisecond)
	assert.Empty(t, c.Calls, "the new call isn't sent to the version that goes")
	close(slow)
	require.NoError(t, <-first)
	require.NoError(t, c.Close())
	e.back(0)
	require.NoError(t, <-second)
}

// A call can be on its way as the machine says goodbye. It never ran, so the new version gets it.
//
// Validates: FR-014d
func TestACallThatMetTheGoodbyeGoesToTheNewVersion(t *testing.T) {
	e := setup(t, nil)
	e.agent.Features = []string{agentproto.FeatureReceived}
	e.agent.ConfirmAfter = time.Minute // the version that goes takes no more calls
	ran := make(chan string, 4)
	e.agent.Handler = func(context.Context, *agentproto.Call) *agentproto.Result { return nil }
	c := e.dial()
	got := make(chan error, 1)
	go func() {
		_, _, err := e.hub.CallWithID(ctxT(t), e.device.ID, "call_1", "battery_status", nil, 5*time.Second, hub.CallOptions{})
		got <- err
	}()
	require.Equal(t, "call_1", (<-c.Calls).ID)
	next := *e.agent
	next.ConfirmAfter = 0
	next.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		ran <- call.ID
		return &agentproto.Result{ID: call.ID, Content: json.RawMessage(`[]`)}
	}
	e.goodbye(c, agentproto.ReasonUpdating)
	require.NoError(t, c.Close())
	c, err := next.Dial(ctxT(t))
	require.NoError(t, err)
	t.Cleanup(func() { _ = c.Close() })
	require.NoError(t, <-got)
	assert.Equal(t, "call_1", <-ran)
}

// Validates: FR-014d
func TestTheWaitForAnUpdateEnds(t *testing.T) {
	e := setup(t, func(c *hub.Config) { c.UpdateWait = 300 * time.Millisecond })
	e.wasConnected(time.Now().Add(-time.Second), agentproto.ReasonUpdating)
	start := time.Now()
	_, err := e.hub.Call(ctxT(t), e.device.ID, "battery_status", nil, time.Second, nil)
	require.ErrorIs(t, err, hub.ErrOffline)
	assert.GreaterOrEqual(t, time.Since(start), 300*time.Millisecond)

	e.wasConnected(time.Now().Add(-3*time.Minute), agentproto.ReasonUpdating) // it didn't come back
	start = time.Now()
	_, err = e.hub.Call(ctxT(t), e.device.ID, "battery_status", nil, time.Second, nil)
	require.ErrorIs(t, err, hub.ErrOffline)
	assert.Less(t, time.Since(start), 250*time.Millisecond)
}

// A call can wait three minutes for a command, and a restart gives it seconds: it was cut off.
//
// Validates: FR-014c
func TestWrapUpGoesToTheMachinesThatKnowIt(t *testing.T) {
	for name, knows := range map[string]bool{"knows it": true, "doesn't": false} {
		t.Run(name, func(t *testing.T) {
			e := setup(t, nil)
			if knows {
				e.agent.Features = []string{agentproto.FeatureWrapUp}
			}
			release := make(chan struct{})
			e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
				<-release
				return &agentproto.Result{ID: call.ID, Content: json.RawMessage(`[]`)}
			}
			c := e.dial()
			got := make(chan error, 1)
			go func() {
				_, err := e.hub.Call(ctxT(t), e.device.ID, "shell_run", nil, 5*time.Second, nil)
				got <- err
			}()
			<-c.Calls
			e.hub.WrapUp(ctxT(t))
			if knows {
				select {
				case <-c.WrapUps:
				case <-time.After(2 * time.Second):
					t.Error("not told")
				}
			}
			close(release)
			require.NoError(t, <-got, "the connection lasts")
		})
	}
}
