package agentproto

import (
	"cmp"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"fmt"
	"slices"
	"strconv"
)

// AuditHashSize is the length of an audit row's chain hash (SHA-256).
const AuditHashSize = sha256.Size

// auditChainLabel starts every hashed row, so the hash can't be mistaken for one of anything
// else.
const auditChainLabel = "latchkey audit chain v1"

// ChainedRow is what an audit row's chain hash covers: the fields a machine receives in an
// audit page, so the machine can check the chain itself.
type ChainedRow struct {
	Seq        int64
	CallID     string
	At         int64 // milliseconds since 1970
	Tool       string
	Surface    string
	Outcome    string
	DurationMS int64
}

// AuditHash is a row's place in its machine's chain: SHA-256 over the label, the previous
// row's hash (nil for the first row, read as 32 zero bytes), and each field, every one written
// as an 8-byte big-endian length and its bytes (numbers in decimal). The length before each
// field means no two different rows hash the same input (data-model.md, audit_log).
func AuditHash(prev []byte, r ChainedRow) []byte {
	if prev == nil {
		prev = make([]byte, AuditHashSize)
	}
	h := sha256.New()
	field := func(s string) {
		var n [8]byte
		binary.BigEndian.PutUint64(n[:], uint64(len(s)))
		h.Write(n[:])
		h.Write([]byte(s))
	}
	field(auditChainLabel)
	field(string(prev))
	field(strconv.FormatInt(r.Seq, 10))
	field(r.CallID)
	field(strconv.FormatInt(r.At, 10))
	field(r.Tool)
	field(r.Surface)
	field(r.Outcome)
	field(strconv.FormatInt(r.DurationMS, 10))
	return h.Sum(nil)
}

// VerifyAuditChain checks an audit page against the agent's last checkpoint (FR-634d): the
// relay's row fromSeq with hash fromHash (hex; 0 and "" before the first), which the relay
// chained by fromTime (milliseconds since 1970, the relay's clock). Rows after the checkpoint
// must follow on from it, one by one and each with the right hash; the checkpoint's own row, if
// in the page, must still have its hash; and no row at or before it may have started after
// fromTime, which would mean the relay's chain went back. Rows still running (seq 0) are left out,
// and so are older rows, which earlier checks verified. Without a checkpoint (fromSeq 0) a page
// that doesn't start at row 1 has its first chained row taken as given, since its predecessor is
// outside the page. It returns the newest row's place and hash: the next checkpoint.
func VerifyAuditChain(fromSeq int64, fromHash string, fromTime int64, entries []AuditEntry) (int64, string, error) {
	var after []AuditEntry
	seen := map[int64]bool{}
	for _, e := range entries {
		switch {
		case e.Seq == 0:
			continue
		case seen[e.Seq]:
			return 0, "", fmt.Errorf("the relay lists row %d twice", e.Seq)
		case e.Seq <= fromSeq && e.At > fromTime:
			return 0, "", fmt.Errorf("the relay's chain went back: row %d is from after the last checkpoint at row %d", e.Seq, fromSeq)
		case e.Seq == fromSeq && e.Hash != fromHash:
			return 0, "", fmt.Errorf("the relay's row %d changed since the last checkpoint", e.Seq)
		case e.Seq > fromSeq:
			after = append(after, e)
		}
		seen[e.Seq] = true
	}
	slices.SortFunc(after, func(a, b AuditEntry) int { return cmp.Compare(a.Seq, b.Seq) })
	seq, hash := fromSeq, fromHash
	prev, err := hex.DecodeString(fromHash)
	if err != nil || (fromSeq > 0 && len(prev) != AuditHashSize) {
		return 0, "", fmt.Errorf("the last checkpoint's hash isn't a %d-byte hash", AuditHashSize)
	}
	if fromSeq == 0 {
		prev = nil
		if len(after) > 0 && after[0].Seq > 1 {
			first := after[0]
			if prev, err = hex.DecodeString(first.Hash); err != nil || len(prev) != AuditHashSize {
				return 0, "", fmt.Errorf("the relay's row %d has no %d-byte hash", first.Seq, AuditHashSize)
			}
			seq, hash, after = first.Seq, first.Hash, after[1:]
		}
	}
	for _, e := range after {
		if e.Seq != seq+1 {
			return 0, "", fmt.Errorf("the relay's chain skips from row %d to row %d", seq, e.Seq)
		}
		want := AuditHash(prev, ChainedRow{
			Seq: e.Seq, CallID: e.CallID, At: e.At, Tool: e.Tool, Surface: e.Surface,
			Outcome: e.Outcome, DurationMS: e.DurationMS,
		})
		if hex.EncodeToString(want) != e.Hash {
			return 0, "", fmt.Errorf("the relay's row %d doesn't match its hash", e.Seq)
		}
		seq, hash, prev = e.Seq, e.Hash, want
	}
	return seq, hash, nil
}
