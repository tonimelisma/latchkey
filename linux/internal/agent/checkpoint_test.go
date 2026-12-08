package agent

import (
	"context"
	"encoding/hex"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/activity"
	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// checkpointRelay stands in for a relay with the audit chain: it answers audit pages with its
// rows and the last checkpoint it kept, and keeps checkpoints that name one of its rows.
type checkpointRelay struct {
	mu      sync.Mutex
	rows    []agentproto.AuditEntry
	witness *agentproto.AuditWitness
	saved   []*agentproto.AuditCheckpoint
}

func (r *checkpointRelay) add(callID string, at time.Time) {
	r.mu.Lock()
	defer r.mu.Unlock()
	var prev []byte
	if n := len(r.rows); n > 0 {
		prev, _ = hex.DecodeString(r.rows[n-1].Hash)
	}
	e := agentproto.AuditEntry{
		CallID: callID, At: at.UnixMilli(), Tool: "shell_run", Outcome: "ok", DurationMS: 5,
		Seq: int64(len(r.rows) + 1), Surface: "Claude",
	}
	e.Hash = hex.EncodeToString(agentproto.AuditHash(prev, agentproto.ChainedRow{
		Seq: e.Seq, CallID: e.CallID, At: e.At,
		Tool: e.Tool, Surface: e.Surface, Outcome: e.Outcome, DurationMS: e.DurationMS,
	}))
	r.rows = append(r.rows, e)
}

func (r *checkpointRelay) serve(t *testing.T, audits chan<- *agentproto.Audit, saved chan<- *agentproto.AuditCheckpointSaved) *websocket.Conn {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		ws, err := websocket.Accept(w, req, nil)
		if err != nil {
			return
		}
		defer ws.CloseNow() //nolint:errcheck // the test's end
		for {
			_, data, err := ws.Read(req.Context())
			if err != nil {
				return
			}
			m, err := agentproto.Decode(data)
			if err != nil {
				continue
			}
			r.mu.Lock()
			switch m := m.(type) {
			case *agentproto.AuditRequest:
				page := &agentproto.Audit{ID: m.ID, Entries: []agentproto.AuditEntry{}, Witness: r.witness}
				for _, e := range r.rows {
					if e.At >= m.Since {
						page.Entries = append(page.Entries, e)
					}
				}
				audits <- page
			case *agentproto.AuditCheckpoint:
				r.saved = append(r.saved, m)
				now := time.Now().UnixMilli()
				r.witness = &agentproto.AuditWitness{
					RelaySeq: m.RelaySeq, RelayHash: m.RelayHash, AgentSeq: m.AgentSeq,
					AgentHash: m.AgentHash, AgentTime: m.AgentTime, RelayTime: now,
				}
				saved <- &agentproto.AuditCheckpointSaved{ID: m.ID, Saved: true, RelayTime: now}
			}
			r.mu.Unlock()
		}
	}))
	t.Cleanup(srv.Close)
	ws, resp, err := websocket.Dial(context.Background(), "ws"+strings.TrimPrefix(srv.URL, "http"), nil)
	require.NoError(t, err)
	if resp != nil && resp.Body != nil {
		_ = resp.Body.Close()
	}
	t.Cleanup(func() { _ = ws.CloseNow() })
	return ws
}

func lastAudit(t *testing.T, log *activity.Log) activity.Entry {
	t.Helper()
	events := log.Recent("audit", 10)
	require.NotEmpty(t, events)
	return events[len(events)-1]
}

// The server checks the relay's chain from its own record of the last checkpoint, sends a
// checkpoint after a clean check, and reports a relay row that changed instead of sending one.
// Validates: FR-634d, FR-1050
func TestAuditCheckpoints(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	p := config.PathsFor(t.TempDir(), "", "", "")
	log, err := activity.Open(activity.Files{Dir: p.Activity, Old: p.ActivityV0})
	require.NoError(t, err)
	relay := &checkpointRelay{}
	start := time.Now().Add(-2 * time.Hour).UTC().Truncate(time.Millisecond)
	for i, id := range []string{"call_one", "call_two"} {
		at := start.Add(time.Duration(i) * time.Minute)
		require.NoError(t, log.Add(activity.Entry{Kind: "call", CallID: id, Tool: "shell_run", At: at}))
		relay.add(id, at)
	}
	audits := make(chan *agentproto.Audit, 4)
	saved := make(chan *agentproto.AuditCheckpointSaved, 4)
	c := &conn{ws: relay.serve(t, audits, saved)}
	a := &Agent{Paths: p, Log: log}

	a.auditCheck(ctx, c, audits, saved)
	require.Len(t, relay.saved, 1, "a clean first check sends a checkpoint")
	assert.EqualValues(t, 2, relay.saved[0].RelaySeq)
	assert.Equal(t, relay.rows[1].Hash, relay.saved[0].RelayHash)
	assert.Zero(t, relay.saved[0].AgentSeq, "a server's log has no chain of its own")
	got := lastAudit(t, log)
	assert.Equal(t, "Audit checkpoint saved: relay row 2", got.Public)
	require.NotNil(t, got.Checkpoint)
	assert.EqualValues(t, 2, got.Checkpoint.RelaySeq)

	// No calls since the checkpoint: the check says there was nothing to compare.
	a.auditCheck(ctx, c, audits, saved)
	recent := log.Recent("audit", 2)
	require.Len(t, recent, 2)
	assert.Equal(t, "Audit check: no calls to compare", recent[0].Public)
	require.Len(t, relay.saved, 2, "a clean check sends a checkpoint even with nothing to compare")

	// One more call; the check goes on from the checkpoint.
	at := time.Now().Add(-2 * time.Minute).UTC().Truncate(time.Millisecond)
	require.NoError(t, log.Add(activity.Entry{Kind: "call", CallID: "call_three", Tool: "shell_run", At: at}))
	relay.add("call_three", at)
	a.auditCheck(ctx, c, audits, saved)
	require.Len(t, relay.saved, 3)
	assert.EqualValues(t, 3, relay.saved[2].RelaySeq)

	// The relay's row 3 changes after the checkpoint: reported, and no checkpoint is sent.
	relay.mu.Lock()
	relay.rows[2].Outcome, relay.rows[2].Hash = "error", strings.Repeat("00", 32)
	relay.mu.Unlock()
	a.auditCheck(ctx, c, audits, saved)
	assert.Len(t, relay.saved, 3, "no checkpoint past a break")
	got = lastAudit(t, log)
	assert.True(t, got.IsError)
	assert.Equal(t, "Audit check: the relay's audit doesn't hold together: the relay's row 3 changed since the last checkpoint", got.Public)
}
