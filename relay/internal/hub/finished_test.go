package hub_test

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/hub"
	"github.com/tonimelisma/latchkey/relay/internal/store"
)

// Validates: FR-1037
func TestAServerTellsOfALongCommand(t *testing.T) {
	type told struct {
		device store.Device
		m      *agentproto.CommandFinished
	}
	got := make(chan told, 1)
	e := setup(t, func(c *hub.Config) {
		c.CommandFinished = func(_ context.Context, d store.Device, m *agentproto.CommandFinished) { got <- told{d, m} }
	})
	server := dialAgent(t, e.machine(e.user, store.KindLinux))
	assert.True(t, server.Welcome.TellsFinished)
	require.NoError(t, server.Send(ctxT(t), &agentproto.CommandFinished{Command: "make", Seconds: 600}))
	select {
	case one := <-got:
		assert.Equal(t, store.KindLinux, one.device.Kind)
		assert.Equal(t, "make", one.m.Command)
	case <-time.After(3 * time.Second):
		t.Fatal("not passed on")
	}

	mac := e.dial() // tells its owner itself, so it isn't asked
	assert.False(t, mac.Welcome.TellsFinished)
	require.NoError(t, mac.Send(ctxT(t), &agentproto.CommandFinished{Command: "make", Seconds: 600}))
	e.waitOnline(false)
}
