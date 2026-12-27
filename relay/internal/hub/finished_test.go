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
	machine := e.machine(e.user, store.KindLinux)
	server := dialAgent(t, machine)
	assert.True(t, server.Welcome.TellsFinished)
	require.NoError(t, server.Send(ctxT(t), &agentproto.CommandFinished{Command: "make", Seconds: 600}))
	select {
	case one := <-got:
		assert.Equal(t, store.KindLinux, one.device.Kind)
		assert.Equal(t, "make", one.m.Command)
	case <-time.After(3 * time.Second):
		t.Fatal("not passed on")
	}

	// Short commands and a flood of long ones aren't passed on, and the server stays connected.
	require.NoError(t, server.Send(ctxT(t), &agentproto.CommandFinished{Command: "short", Seconds: 299}))
	for range 30 {
		require.NoError(t, server.Send(ctxT(t), &agentproto.CommandFinished{Command: "many", Seconds: 600}))
	}
	var many int
	for quiet := false; !quiet; {
		select {
		case one := <-got:
			require.Equal(t, "many", one.m.Command)
			many++
		case <-time.After(500 * time.Millisecond):
			quiet = true
		}
	}
	assert.Equal(t, 9, many, "10 at once, with the first")

	again := dialAgent(t, machine) // a new connection brings no new allowance
	require.NoError(t, again.Send(ctxT(t), &agentproto.CommandFinished{Command: "again", Seconds: 600}))
	select {
	case one := <-got:
		t.Fatalf("passed on %q", one.m.Command)
	case <-time.After(500 * time.Millisecond):
	}

	mac := e.dial() // tells its owner itself, so it isn't asked
	assert.False(t, mac.Welcome.TellsFinished)
	require.NoError(t, mac.Send(ctxT(t), &agentproto.CommandFinished{Command: "make", Seconds: 600}))
	e.waitOnline(false)
}
