package mcpserver_test

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/internal/store"
)

// A tool list stored before the relay had a rule keeps every tool but the one that breaks it.
//
// Validates: FR-091a
func TestAStoredListLosesOnlyItsBrokenTool(t *testing.T) {
	e := setup(t)
	e.pair()
	require.NoError(t, e.store.PutDeviceState(context.Background(), store.DeviceState{
		DeviceID: e.device.ID, LastSeenAt: time.Now(),
		ToolsJSON: []byte(`[
			{"name": "names_the_caller", "inputSchema": {"type": "object", "properties": {"caller": {"type": "string"}}}},
			{"name": "battery_status", "inputSchema": {"type": "object"}}
		]`),
	}))
	names := toolNames(t, e.client("", nil))
	assert.Contains(t, names, "battery_status")
	assert.NotContains(t, names, "names_the_caller")
}
