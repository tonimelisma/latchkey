package mcpserver_test

import (
	"context"
	"encoding/json"
	"log/slog"
	"strings"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/internal/events"
	"github.com/tonimelisma/latchkey/relay/internal/store"
	"github.com/tonimelisma/latchkey/relay/internal/trace"
)

// Reports of 2026-11-29 had every connection event twice in the relay's log: the trace's EVENT
// line and the log's INFO line of the same event. Each event is there once, with the label of
// the machine it was about.
// Validates: FR-1442
func TestEachEventIsOnceInTheRelaysLog(t *testing.T) {
	e, intake, ring, priv := fullEnv(t, 5*time.Second, 0)
	go e.ms.SendReports(ctx(t))
	sharingMac(t, e, 0, partAnswer)
	rec := events.New(nil, slog.New(ring.Wrap(slog.DiscardHandler)), nil)
	rec.TraceTo(func(ev store.Event) {
		e.traces.Append(ev.UserID, ev.At, trace.Event(ev.Kind, ev.Detail, e.device.Name))
	})
	rec.Record(context.Background(), store.Event{Kind: events.MacConnected, UserID: e.user.ID, DeviceID: e.device.ID, Detail: "app 9.8.7 on macOS 26.1"})

	cs := e.client(stateful, nil)
	for _, name := range []string{"browser_look", "logins_fill"} {
		_, err := cs.CallTool(ctx(t), &mcp.CallToolParams{Name: name, Arguments: map[string]any{"page": "pk4m2"}})
		require.NoError(t, err)
	}
	res, err := cs.CallTool(ctx(t), &mcp.CallToolParams{Name: "feedback", Arguments: map[string]any{
		"summary": "The Mac reconnected", "details": "a call failed",
	}})
	require.NoError(t, err)
	require.False(t, res.IsError, text(t, res))

	r := openOne(t, intake, priv)
	var hits []string
	for _, l := range r["relay_log"].([]any) {
		if strings.Contains(l.(string), "app 9.8.7") {
			hits = append(hits, l.(string))
		}
	}
	all, _ := json.Marshal(r["relay_log"])
	require.Len(t, hits, 1, "the event once: %s", all)
	assert.Contains(t, hits[0], "machine 1", "with the machine's label")
}
