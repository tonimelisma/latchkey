package store_test

import (
	"context"
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/store"
)

// checkChain recomputes a machine's chain from its audit page, as the machine would.
func checkChain(t *testing.T, rows []store.AuditEntry) {
	t.Helper()
	var prev []byte
	for i, r := range rows {
		require.EqualValues(t, i+1, r.Seq, "row %d's place in the chain", i)
		want := agentproto.AuditHash(prev, agentproto.ChainedRow{
			Seq: r.Seq, CallID: r.CallID, At: r.At.UnixMilli(), Tool: r.Tool, Surface: r.Surface,
			Outcome: r.Outcome, DurationMS: r.Duration.Milliseconds(),
		})
		require.Equal(t, want, r.Hash, "row %d's hash", i)
		prev = r.Hash
	}
}

// A machine's rows form a hash chain in the order the calls ended, and a chained row can't be
// changed. Validates: FR-022c
func TestAuditChain(t *testing.T) {
	ctx := context.Background()
	s := open(t)
	u := newUser(t, s)
	d := newDevice(t, s, u.ID)
	e := store.AuditEntry{
		UserID: u.ID, DeviceID: d.ID, At: t0, Tool: "shell_run", Surface: "Claude",
		Outcome: store.OutcomeError, CallID: "call_000000000000000000000000AA",
	}
	running, err := s.StartAudit(ctx, e)
	require.NoError(t, err)
	done := e
	done.CallID, done.At, done.Outcome = "call_000000000000000000000000AB", t0.Add(time.Second), store.OutcomeOffline
	require.NoError(t, s.AddAudit(ctx, done))

	rows, _, err := s.AuditForDevice(ctx, d.ID, 0, 10)
	require.NoError(t, err)
	require.Len(t, rows, 2)
	assert.Zero(t, rows[0].Seq, "a call still running isn't chained yet")
	assert.Nil(t, rows[0].Hash)
	checkChain(t, rows[1:])

	require.NoError(t, s.FinishAudit(ctx, running, store.OutcomeOK, 2*time.Second))
	require.ErrorIs(t, s.FinishAudit(ctx, running, store.OutcomeError, 0), store.ErrNotFound,
		"a chained row is final")
	rows, _, err = s.AuditForDevice(ctx, d.ID, 0, 10)
	require.NoError(t, err)
	assert.EqualValues(t, 2, rows[0].Seq, "chained when it ended, after the offline call")
	assert.Equal(t, store.OutcomeOK, rows[0].Outcome)
	checkChain(t, []store.AuditEntry{rows[1], rows[0]})
}

// Each machine has its own chain, and calls ending at once still number 1, 2, 3, … without a gap.
// Validates: FR-022c
func TestAuditChainPerMachineUnderLoad(t *testing.T) {
	ctx := context.Background()
	s := open(t)
	u := newUser(t, s)
	a, b := newDevice(t, s, u.ID), newDevice(t, s, u.ID)
	var wg sync.WaitGroup
	for i := range 40 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			dev := a.ID
			if i%2 == 1 {
				dev = b.ID
			}
			assert.NoError(t, s.AddAudit(ctx, store.AuditEntry{
				UserID: u.ID, DeviceID: dev, At: t0.Add(time.Duration(i) * time.Millisecond),
				Tool: "battery_status", Outcome: store.OutcomeOK, CallID: fmt.Sprintf("call_%026d", i),
			}))
		}()
	}
	wg.Wait()
	for _, dev := range []string{a.ID, b.ID} {
		rows, _, err := s.AuditForDevice(ctx, dev, 0, 100)
		require.NoError(t, err)
		require.Len(t, rows, 20)
		bySeq := make([]store.AuditEntry, len(rows))
		for _, r := range rows {
			require.True(t, r.Seq >= 1 && r.Seq <= 20, "seq %d", r.Seq)
			bySeq[r.Seq-1] = r
		}
		checkChain(t, bySeq)
	}
}

// Rows a stopped relay left running (and rows from before the chain) are closed and chained at
// the next start, as error, oldest first. Validates: FR-022c
func TestCloseUnfinishedAudits(t *testing.T) {
	ctx := context.Background()
	s := open(t)
	u := newUser(t, s)
	d := newDevice(t, s, u.ID)
	for i := range 3 {
		_, err := s.StartAudit(ctx, store.AuditEntry{
			UserID: u.ID, DeviceID: d.ID, At: t0.Add(time.Duration(i) * time.Second),
			Tool: "shell_run", Outcome: store.OutcomeError, CallID: fmt.Sprintf("call_%026d", i),
		})
		require.NoError(t, err)
	}
	n, err := s.CloseUnfinishedAudits(ctx)
	require.NoError(t, err)
	assert.Equal(t, 3, n)
	rows, _, err := s.AuditForDevice(ctx, d.ID, 0, 10)
	require.NoError(t, err)
	checkChain(t, rows)
	n, err = s.CloseUnfinishedAudits(ctx)
	require.NoError(t, err)
	assert.Zero(t, n, "nothing left to close")
}

// A relay that stops mid-call leaves the row as it knew it: offline when the machine never
// confirmed the call, an error once it did; and a chained row is final. Validates: FR-022d
func TestAuditReceived(t *testing.T) {
	ctx := context.Background()
	s := open(t)
	u := newUser(t, s)
	d := newDevice(t, s, u.ID)
	var ids []int64
	for i := range 3 {
		id, err := s.StartAudit(ctx, store.AuditEntry{
			UserID: u.ID, DeviceID: d.ID, At: t0.Add(time.Duration(i) * time.Second), Tool: "shell_run",
			Outcome: store.OutcomeOffline, CallID: fmt.Sprintf("call_%026d", i),
		})
		require.NoError(t, err)
		ids = append(ids, id)
	}
	require.NoError(t, s.AuditReceived(ctx, ids[1]))
	require.NoError(t, s.FinishAudit(ctx, ids[2], store.OutcomeOffline, time.Second))
	require.NoError(t, s.AuditReceived(ctx, ids[2]), "too late: nothing to change")
	_, err := s.CloseUnfinishedAudits(ctx)
	require.NoError(t, err)

	rows, _, err := s.AuditForDevice(ctx, d.ID, 0, 10)
	require.NoError(t, err)
	require.Len(t, rows, 3)
	assert.Equal(t, store.OutcomeOffline, rows[0].Outcome)
	assert.Equal(t, store.OutcomeError, rows[1].Outcome)
	assert.Equal(t, store.OutcomeOffline, rows[2].Outcome)
	checkChain(t, []store.AuditEntry{rows[2], rows[0], rows[1]}) // in the order they ended
}
