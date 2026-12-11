package hub_test

import (
	"encoding/json"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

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

// The relay restarted for an update (2026-12-11): the machine was back 38 seconds after it, and
// calls in between were told the machine was offline.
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
