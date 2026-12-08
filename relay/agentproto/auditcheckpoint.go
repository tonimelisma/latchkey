package agentproto

import (
	"encoding/hex"
	"fmt"
	"strings"
)

// Added 2026-12-08 (FR-634b, FR-634c, issue #72): checkpoints both ways. After an audit check
// the agent tells the relay the newest relay row it verified and its own log's newest entry;
// the relay keeps both and gives them back in every later audit page, so each side holds
// evidence about the other's log that its owner can't quietly rewrite.
const (
	TypeAuditCheckpoint      Type = "audit_checkpoint"
	TypeAuditCheckpointSaved Type = "audit_checkpoint_saved"
)

// FeatureAuditCheckpoint in Hello.Features says the agent sends audit_checkpoint and reads the
// witness in audit pages.
const FeatureAuditCheckpoint = "audit_checkpoint"

// maxAgentHash bounds the agent's own checksum, in hex: SHA-256 or HMAC-SHA256 is 64.
const maxAgentHash = 128

// AuditCheckpoint is what the agent asks the relay to keep: the relay's row it verified last
// (RelaySeq, RelayHash in hex; 0 and "" while the relay has no chained row for it) and its own
// log's newest entry (AgentSeq, AgentHash in hex), at AgentTime (milliseconds since 1970, the
// agent's clock).
type AuditCheckpoint struct {
	ID        string `json:"id"`
	RelaySeq  int64  `json:"relay_seq"`
	RelayHash string `json:"relay_hash"`
	AgentSeq  int64  `json:"agent_seq"`
	AgentHash string `json:"agent_hash"`
	AgentTime int64  `json:"agent_time"`
}

// AuditCheckpointSaved answers an AuditCheckpoint. Saved is false when the relay's row it names
// isn't in this machine's chain with that hash; RelayTime is the relay's clock when it answered.
type AuditCheckpointSaved struct {
	ID        string `json:"id"`
	Saved     bool   `json:"saved"`
	RelayTime int64  `json:"relay_time"`
}

// AuditWitness is the last checkpoint the relay kept for this machine, in every audit page to an
// agent that announced FeatureAuditCheckpoint; nil when there is none yet. RelayTime is when the
// relay saved it.
type AuditWitness struct {
	RelaySeq  int64  `json:"relay_seq"`
	RelayHash string `json:"relay_hash"`
	AgentSeq  int64  `json:"agent_seq"`
	AgentHash string `json:"agent_hash"`
	AgentTime int64  `json:"agent_time"`
	RelayTime int64  `json:"relay_time"`
}

func (*AuditCheckpoint) MessageType() Type      { return TypeAuditCheckpoint }
func (*AuditCheckpointSaved) MessageType() Type { return TypeAuditCheckpointSaved }

// isHex reports whether s is lower-case hex of at most max characters.
func isHex(s string, max int) bool {
	if len(s) > max || len(s)%2 != 0 || s != strings.ToLower(s) {
		return false
	}
	_, err := hex.DecodeString(s)
	return err == nil
}

func validateAuditCheckpoint(c *AuditCheckpoint) error {
	switch {
	case c.ID == "" || len(c.ID) > maxAuditRequestID:
		return fmt.Errorf("%w: audit_checkpoint needs an id of 1 to %d bytes", ErrProtocolViolation, maxAuditRequestID)
	case c.RelaySeq < 0 || c.AgentSeq < 0 || c.AgentTime < 0:
		return fmt.Errorf("%w: audit_checkpoint numbers can't be negative", ErrProtocolViolation)
	case (c.RelaySeq == 0) != (c.RelayHash == "") || (c.RelayHash != "" && len(c.RelayHash) != 2*AuditHashSize):
		return fmt.Errorf("%w: audit_checkpoint relay_hash must be a %d-byte hash, and only with relay_seq", ErrProtocolViolation, AuditHashSize)
	case !isHex(c.RelayHash, 2*AuditHashSize) || !isHex(c.AgentHash, maxAgentHash):
		return fmt.Errorf("%w: audit_checkpoint hashes must be hex", ErrProtocolViolation)
	case (c.AgentSeq == 0) != (c.AgentHash == ""):
		return fmt.Errorf("%w: audit_checkpoint agent_hash goes with agent_seq", ErrProtocolViolation)
	}
	return nil
}

func validateAuditCheckpointSaved(c *AuditCheckpointSaved) error {
	if c.ID == "" {
		return fmt.Errorf("%w: audit_checkpoint_saved needs an id", ErrProtocolViolation)
	}
	return nil
}
