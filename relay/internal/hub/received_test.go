package hub_test

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/hub"
)

// A machine that doesn't announce received may not send it. Validates: FR-022d
func TestReceivedWithoutTheFeatureIsRefused(t *testing.T) {
	e := setup(t, nil)
	c := e.dial()
	require.NoError(t, c.Send(ctxT(t), &agentproto.Received{ID: "call_A"}))
	code, err := c.Wait(ctxT(t))
	require.NoError(t, err)
	assert.Equal(t, agentproto.CloseProtocolViolation, code)
}

// One received per call is free, as its answer is; more, or one for a call the relay never made,
// count against the connection's allowance. Validates: FR-022d, FR-091
func TestReceivedIsFreeOncePerCall(t *testing.T) {
	e := setup(t, func(c *hub.Config) { c.FrameInterval, c.FrameBurst = time.Hour, 2 })
	e.agent.Features = []string{agentproto.FeatureReceived}
	e.agent.NoHeartbeat = true
	c := e.dial()
	for range 10 {
		received := 0
		_, _, err := e.hub.CallWithID(ctxT(t), e.device.ID, agentproto.NewCallID(), "battery_status", nil, time.Second,
			hub.CallOptions{Received: func() { received++ }})
		require.NoError(t, err)
		assert.LessOrEqual(t, received, 1)
	}
	for range 3 {
		_ = c.Send(context.Background(), &agentproto.Received{ID: "call_A"})
	}
	code, err := c.Wait(ctxT(t))
	require.NoError(t, err)
	assert.Equal(t, agentproto.CloseProtocolViolation, code)
}
