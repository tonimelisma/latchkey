package agentproto

import (
	"crypto/ecdsa"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

const signaturePrefix = "latchkey-agent-v1\n"

// Deadlines.
const (
	DefaultDeadline = 10 * time.Second
	// MaxDeadline leaves 40 s under Claude's documented 240 s per tool call, so the relay always
	// answers first; the shell's 3-minute wait needs it (ADR 0233).
	MaxDeadline     = 200 * time.Second
	DeadlineMetaKey = "latchkey/deadline_ms"
	// ChatMetaKey is the `_meta` key by which any client can name the chat a call belongs to (FR-1441a).
	ChatMetaKey = "latchkey/chat"
	// ReportMetaKey is in an answer's `_meta`, as ReportWanted, when something went wrong and the Owner shares problem
	// reports: the client can send its side of the chat in the `_meta` of a feedback call, under TranscriptMetaKey (FR-1473).
	ReportMetaKey     = "latchkey/report"
	ReportWanted      = "wanted"
	TranscriptMetaKey = "latchkey/transcript"
)

// NewNonce returns 32 random bytes, base64url without padding.
func NewNonce() (string, error) {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(b), nil
}

// SignatureInput is the byte string the agent signs in hello.
func SignatureInput(nonce, deviceID string) []byte {
	return []byte(signaturePrefix + nonce + "\n" + deviceID)
}

// VerifySignature checks a hello signature: ECDSA P-256, SHA-256, ASN.1 DER, base64url unpadded.
func VerifySignature(pub *ecdsa.PublicKey, nonce, deviceID, signature string) error {
	der, err := base64.RawURLEncoding.DecodeString(signature)
	if err != nil || len(der) == 0 {
		return ErrBadSignature
	}
	digest := sha256.Sum256(SignatureInput(nonce, deviceID))
	if !ecdsa.VerifyASN1(pub, digest[:], der) {
		return ErrBadSignature
	}
	return nil
}

// ToolDeadline is the tool's declared deadline, defaulting to 10 s and capped at 200 s. The number
// comes from the Mac: it is clamped as a float before it becomes a Duration, since a huge value
// converted first would wrap around to a negative deadline. Less than a millisecond is one.
func ToolDeadline(t *mcp.Tool) time.Duration {
	ms, ok := t.Meta[DeadlineMetaKey].(float64)
	if !ok || !(ms > 0) { // also refuses NaN
		return DefaultDeadline
	}
	ms = min(max(ms, 1), float64(MaxDeadline/time.Millisecond))
	return time.Duration(ms) * time.Millisecond
}
