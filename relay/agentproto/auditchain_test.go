package agentproto

import (
	"encoding/hex"
	"slices"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// The fixed vector the Mac and Linux agents check their own implementations against
// (data-model.md, audit_log). Validates: FR-022c
func TestAuditHashVector(t *testing.T) {
	first := AuditHash(nil, ChainedRow{
		Seq: 1, CallID: "call_0123456789ABCDEFGHJKMNPQRS", At: 1793160333843,
		Tool: "shell_run", Surface: "Claude", Outcome: "ok", DurationMS: 733,
	})
	second := AuditHash(first, ChainedRow{
		Seq: 2, At: 1793160334000, Tool: "revoke_client",
		Surface: "Latchkey app", Outcome: "error",
	})
	got := hex.EncodeToString(first) + " " + hex.EncodeToString(second)
	const want = "fd63b3b5beacbf37cfffff4f2e88d4e8ae02a83fee08157083e3a2347050be05 b2c97650e0cfe82d095e4eb1323cfeee59db8bf165b10f37c9ac03e8e96b881e"
	if got != want {
		t.Fatalf("AuditHash vector = %s, want %s", got, want)
	}
}

// Moving bytes from one field to the next changes the hash. Validates: FR-022c
func TestAuditHashSeparatesFields(t *testing.T) {
	a := AuditHash(nil, ChainedRow{Seq: 1, Tool: "ab", Surface: "c", Outcome: "ok"})
	b := AuditHash(nil, ChainedRow{Seq: 1, Tool: "a", Surface: "bc", Outcome: "ok"})
	if string(a) == string(b) {
		t.Fatal("rows that differ only in where a field ends hash the same")
	}
}

func chainOf(rows ...ChainedRow) []AuditEntry {
	var prev []byte
	var out []AuditEntry
	for _, r := range rows {
		prev = AuditHash(prev, r)
		out = append(out, AuditEntry{
			CallID: r.CallID, At: r.At, Tool: r.Tool, Surface: r.Surface, Outcome: r.Outcome,
			DurationMS: r.DurationMS, Seq: r.Seq, Hash: hex.EncodeToString(prev),
		})
	}
	return out
}

// An agent checks the relay's chain from its last checkpoint: rows after it must follow on from
// it without a gap and hash right; the checkpoint's own row, if in the page, must be unchanged.
// Validates: FR-634d
func TestVerifyAuditChain(t *testing.T) {
	rows := chainOf(
		ChainedRow{Seq: 1, CallID: "call_A", At: 1, Tool: "shell_run", Outcome: "ok"},
		ChainedRow{Seq: 2, CallID: "call_B", At: 2, Tool: "shell_run", Outcome: "ok"},
		ChainedRow{Seq: 3, CallID: "call_C", At: 3, Tool: "shell_run", Outcome: "error"},
	)
	running := AuditEntry{CallID: "call_D", At: 4, Tool: "shell_run", Outcome: "error"}

	seq, hash, err := VerifyAuditChain(0, "", 0, append(slices.Clone(rows), running))
	require.NoError(t, err)
	assert.EqualValues(t, 3, seq)
	assert.Equal(t, rows[2].Hash, hash)

	seq, hash, err = VerifyAuditChain(1, rows[0].Hash, 1, []AuditEntry{rows[2], rows[1]})
	require.NoError(t, err, "from a checkpoint, in any order")
	assert.EqualValues(t, 3, seq)
	assert.Equal(t, rows[2].Hash, hash)

	seq, hash, err = VerifyAuditChain(3, rows[2].Hash, 3, nil)
	require.NoError(t, err, "nothing new")
	assert.EqualValues(t, 3, seq)
	assert.Equal(t, rows[2].Hash, hash)

	// No checkpoint yet and a page that starts at row 2 (its window began after row 1): row 2 is
	// taken as given, and the rest checked from it.
	seq, hash, err = VerifyAuditChain(0, "", 0, rows[1:])
	require.NoError(t, err)
	assert.EqualValues(t, 3, seq)
	assert.Equal(t, rows[2].Hash, hash)
	tampered := slices.Clone(rows[1:])
	tampered[1].Tool = "files_write"
	_, _, err = VerifyAuditChain(0, "", 0, tampered)
	require.ErrorContains(t, err, "the relay's row 3 doesn't match its hash")

	edited := slices.Clone(rows)
	edited[1].Outcome = "timeout"
	_, _, err = VerifyAuditChain(0, "", 0, edited)
	require.ErrorContains(t, err, "the relay's row 2 doesn't match its hash")

	_, _, err = VerifyAuditChain(0, "", 0, []AuditEntry{rows[0], rows[2]})
	require.ErrorContains(t, err, "the relay's chain skips from row 1 to row 3")

	_, _, err = VerifyAuditChain(1, rows[1].Hash, 1, rows)
	require.ErrorContains(t, err, "the relay's row 1 changed since the last checkpoint")

	// Rows 4 and 5 were removed after a checkpoint at row 5 (time 5): the next call is row 4 again,
	// started after the checkpoint.
	rewound := chainOf(
		ChainedRow{Seq: 1, CallID: "call_A", At: 1, Tool: "shell_run", Outcome: "ok"},
		ChainedRow{Seq: 2, CallID: "call_B", At: 2, Tool: "shell_run", Outcome: "ok"},
		ChainedRow{Seq: 3, CallID: "call_C", At: 3, Tool: "shell_run", Outcome: "error"},
		ChainedRow{Seq: 4, CallID: "call_E", At: 9, Tool: "shell_run", Outcome: "ok"},
	)
	_, _, err = VerifyAuditChain(5, strings.Repeat("ab", 32), 5, rewound[3:])
	require.ErrorContains(t, err, "the relay's chain went back: row 4 is from after the last checkpoint at row 5")

	twice := append(slices.Clone(rows), rows[2])
	_, _, err = VerifyAuditChain(0, "", 0, twice)
	require.ErrorContains(t, err, "the relay lists row 3 twice")
}
