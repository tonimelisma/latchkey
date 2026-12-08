package agentproto

import (
	"encoding/hex"
	"testing"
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
