package mcpserver_test

import (
	"bytes"
	"log/slog"
	"sync"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/mcpserver"
	"github.com/tonimelisma/latchkey/relay/internal/testagent"
)

type safeBuffer struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (s *safeBuffer) Write(p []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.b.Write(p)
}

func (s *safeBuffer) String() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.b.String()
}

// A tool turned on in the middle of a chat never reached that chat (a problem report of
// 2026-12-26), and nothing logged told whether the relay's list lacked it or Claude's app kept an
// old one: the relay logs each change of the list and each list it serves.
//
// Validates: FR-062a
func TestToolListChangesAndReadsAreLogged(t *testing.T) {
	var out safeBuffer
	e := setupWith(t, mcpserver.Options{Logger: slog.New(slog.NewTextHandler(&out, nil))})
	e.pair()
	c := e.connectMac()
	cs := e.client(stateful, nil)
	require.Equal(t, []string{"battery_status", "machines"}, toolNames(t, cs))
	assert.Contains(t, out.String(), `msg="tool list read"`)
	assert.Contains(t, out.String(), "tools=2")

	added := testagent.BatteryStatusTool()
	added.Name = "new_tool"
	require.NoError(t, c.Send(ctx(t), &agentproto.ToolsUpdate{Tools: []*mcp.Tool{testagent.BatteryStatusTool(), added}}))
	require.Eventually(t, func() bool { return len(toolNames(t, cs)) == 3 }, 5*time.Second, 20*time.Millisecond)
	assert.Contains(t, out.String(), `msg="tool list changed"`)
	assert.Contains(t, out.String(), "added=new_tool")
	assert.Contains(t, out.String(), "tools=3")
}

// Each Owner has their own tools, but the SDK marks every list "public", which lets anything
// between the relay and Claude keep one Owner's list and serve it to another.
//
// Validates: FR-062b
func TestTheToolListIsPrivateToItsOwner(t *testing.T) {
	e := setup(t)
	e.pair()
	e.connectMac()
	list, err := e.client(stateless, nil).ListTools(ctx(t), nil)
	require.NoError(t, err)
	require.NotEmpty(t, list.Tools)
	assert.Equal(t, "private", list.CacheScope)
	assert.Zero(t, list.TTLMs, "a list is stale at once, so a tool turned on shows at the next read")
}
