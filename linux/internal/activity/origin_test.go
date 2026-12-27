package activity_test

import (
	"bytes"
	"encoding/json"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/activity"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// Where a call came from is kept in its line, exported with it, and shown to the Owner: Claude's
// own words first, else the app's name.
// Validates: FR-637d
func TestWhereACallCameFrom(t *testing.T) {
	f := files(t)
	log := open(t, f)
	origin := &agentproto.Origin{Caller: "Claude Duet: tidy the server", Chat: "3f9a51c2", ToolUse: "toolu_01AbC"}
	at := time.Date(2026, 12, 11, 9, 0, 0, 0, time.UTC)
	add := func(n int, client string, o *agentproto.Origin) {
		require.NoError(t, log.Add(activity.Entry{
			At: at.Add(time.Duration(n) * time.Second), Kind: "call", CallID: "c", Tool: "shell_run", Client: client, Origin: o,
			Arguments: json.RawMessage(`{}`), Result: json.RawMessage(`[]`),
		}))
	}
	add(0, "Claude", origin)
	add(1, "Claude", &agentproto.Origin{Chat: "77777777"})
	add(2, "Claude", nil)

	got, _ := export(t, f, "2026-12-11", "2026-12-11")
	require.Len(t, got, 3)
	assert.Contains(t, got[0], `"origin":{"caller":"Claude Duet: tidy the server","chat":"3f9a51c2","tool_use":"toolu_01AbC"}`)
	assert.NotContains(t, got[2], "origin", "left out when there is none")

	entries, err := f.Between(at.Add(-time.Minute), at.Add(time.Minute), func(*activity.Entry) bool { return true })
	require.NoError(t, err)
	require.Len(t, entries, 3)
	assert.Equal(t, origin, entries[0].Origin)
	var out bytes.Buffer
	activity.Print(&out, entries, 10)
	assert.Contains(t, out.String(), "shell_run from Claude Duet: tidy the server [chat 3f9a51c2] (ok")
	assert.Contains(t, out.String(), "shell_run from Claude [chat 77777777] (ok")
	assert.Contains(t, out.String(), "shell_run from Claude (ok")
}
