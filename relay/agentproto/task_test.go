package agentproto

import (
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// No machine may offer the tools the relay uses to ask about a task, so the AI can never be shown them.
// Validates: FR-1072
func TestNoMachineMayOfferTheTaskTools(t *testing.T) {
	for _, name := range []string{TaskGetTool, TaskCancelTool} {
		sound, leftOut := SoundTools([]*mcp.Tool{{Name: name, InputSchema: map[string]any{"type": "object"}}})
		if len(sound) != 0 || len(leftOut) != 1 {
			t.Fatalf("%s: kept %v, left out %v", name, sound, leftOut)
		}
	}
}
