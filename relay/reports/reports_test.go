package reports_test

import (
	"crypto/sha256"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/reports"
)

// Spec 014 FR-1413, FR-1430: a report sealed to the developer's key opens only with its private
// key, and its sealed bytes hold none of its words.
// Validates: FR-1413, FR-1430
func TestASealedReportOpensOnlyWithTheDevelopersKey(t *testing.T) {
	pub, priv, err := reports.GenerateKey()
	require.NoError(t, err)
	pk, err := reports.PublicKey(pub)
	require.NoError(t, err)
	r := reports.Report{
		At: time.Date(2026, 11, 23, 5, 45, 16, 0, time.UTC), Summary: "Safari script failed",
		Details: "browser_act script answered theAnswer is not defined", Client: "claude-code", Reporter: "3f9a",
	}
	sealed, err := reports.Seal(pk, r)
	require.NoError(t, err)
	assert.True(t, reports.Shaped(sealed))
	assert.NotContains(t, string(sealed), "Safari", "nothing readable")

	k, err := reports.PrivateKey(priv)
	require.NoError(t, err)
	got, err := reports.Open(k, sealed)
	require.NoError(t, err)
	r.Format = 1
	assert.Equal(t, r, got)

	_, otherPriv, err := reports.GenerateKey()
	require.NoError(t, err)
	other, err := reports.PrivateKey(otherPriv)
	require.NoError(t, err)
	_, err = reports.Open(other, sealed)
	assert.Error(t, err, "another key opens nothing")
}

// FR-1420: the intake takes only report-shaped bytes, within the size limit.
// Validates: FR-1420
func TestOnlyReportShapedBytesPass(t *testing.T) {
	assert.False(t, reports.Shaped([]byte("LKR1hello")))
	assert.False(t, reports.Shaped([]byte(strings.Repeat("x", 2000))))
	assert.False(t, reports.Shaped(append([]byte(reports.Magic), make([]byte, reports.MaxSealed)...)))
}

// FR-1420: a proof of work is found by the sender and checked cheaply; it is bound to the report
// and the hour.
// Validates: FR-1420
func TestProofOfWork(t *testing.T) {
	sealed := []byte("LKR1 some sealed bytes")
	hour := reports.Hour(time.Date(2026, 11, 23, 5, 45, 0, 0, time.UTC))
	assert.Equal(t, "2026-11-23T05Z", hour)
	nonce := reports.Prove(sealed, hour, 12)
	assert.True(t, reports.Proven(sealed, hour, nonce, 12))
	assert.False(t, reports.Proven([]byte("LKR1 other bytes"), hour, nonce, 12), "bound to the report")
	assert.False(t, reports.Proven(sealed, "2026-11-23T06Z", nonce, 12), "bound to the hour")
}

// The proof is the contract's (docs/design/contracts/feedback-intake.md): SHA-256 of (SHA-256 of
// the body, the hour, the nonce as 8 bytes big-endian). These nonces were found by the relay of
// 2026-11-28, so relays and intakes of either side of a change keep accepting each other.
// Validates: FR-1420
func TestProofOfWorkKeepsTheContractsHash(t *testing.T) {
	sealed := []byte("LKR1 a report as the contract hashes it")
	assert.Equal(t, uint64(5119), reports.Prove(sealed, "2026-11-29T05Z", 12))
	assert.Equal(t, uint64(163272), reports.Prove(sealed, "2026-11-29T05Z", 16))
	assert.True(t, reports.Proven(sealed, "2026-11-29T05Z", 163272, 16))
}

// Regression: Prove hashed the whole
// sealed report again for every nonce it tried, so a 5 MB report cost about a million times
// 5 MB of hashing: hours on a small server, the proof's hour gone before it was found, the intake
// refusing it, and the next try starting over (FR-1414: the report was never delivered). The
// report's own hash is taken once, so proving costs about one pass over the report whatever its
// size; timed against that pass, so the test holds on a fast or a slow machine.
// Validates: FR-1414
func TestProvingALargeReportHashesItOnce(t *testing.T) {
	sealed := append([]byte(reports.Magic), make([]byte, reports.MaxSealed-len(reports.Magic))...)
	onePass := time.Duration(1<<63 - 1)
	for range 3 {
		start := time.Now()
		_ = sha256.Sum256(sealed)
		onePass = min(onePass, time.Since(start))
	}
	start := time.Now()
	nonce := reports.Prove(sealed, "2026-11-29T05Z", 12) // about 4000 tries
	took := time.Since(start)
	require.True(t, reports.Proven(sealed, "2026-11-29T05Z", nonce, 12))
	// A pass for every try would take nonce passes. A quarter of that leaves a busy computer room.
	limit := time.Duration(nonce) * onePass / 4
	assert.Less(t, took, limit, "proving a %d-byte report took %s, one pass over it %s (nonce %d)",
		len(sealed), took, onePass, nonce)
}

// The built-in developer key is a valid public key of this suite.
func TestTheDefaultDeveloperKeyReads(t *testing.T) {
	_, err := reports.PublicKey(reports.DefaultDeveloperKey())
	require.NoError(t, err)
	assert.Contains(t, reports.DefaultIntakeURL, "https://")
}
