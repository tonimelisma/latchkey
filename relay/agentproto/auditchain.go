package agentproto

import (
	"crypto/sha256"
	"encoding/binary"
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
