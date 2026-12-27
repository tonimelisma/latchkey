package agentproto

import (
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// Spec 014 FR-1445: no machine may offer the tool the relay uses to ask for a report's part, so
// Claude can never be shown it.
func TestNoMachineMayOfferTheReportPartTool(t *testing.T) {
	sound, leftOut := SoundTools([]*mcp.Tool{{Name: ReportPartTool, InputSchema: map[string]any{"type": "object"}}})
	if len(sound) != 0 || len(leftOut) != 1 {
		t.Fatalf("kept %v, left out %v", sound, leftOut)
	}
}

// The requirements this file's tests cite (docs/requirements/; script/process-check).
// Validates: FR-1445
