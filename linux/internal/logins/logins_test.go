package logins

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
)

func list(at time.Time, passwords ...string) *agentproto.Logins {
	l := &agentproto.Logins{At: at, Logins: []agentproto.Login{}}
	for _, p := range passwords {
		l.Logins = append(l.Logins, agentproto.Login{Site: "example.com", User: "sam", Password: p})
	}
	return l
}

// Validates: FR-1724
func TestTheNewestListIsKeptWhole(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "logins")
	path := filepath.Join(dir, "list.json")
	s := New(dir)
	held, err := s.Load()
	require.NoError(t, err)
	assert.Nil(t, held)

	at := time.Date(2026, 12, 1, 10, 0, 0, 0, time.UTC)
	keep := func(l *agentproto.Logins) bool {
		kept, err := s.Replace(l)
		require.NoError(t, err)
		return kept
	}
	assert.True(t, keep(list(at, "one", "two")))
	assert.False(t, keep(list(at, "one", "two")), "the same list again")
	assert.True(t, keep(list(at, "changed within the second")))
	assert.True(t, keep(list(at.Add(time.Hour), "three")))
	assert.False(t, keep(list(at.Add(time.Minute), "late")), "an older list that came late")
	held, err = New(dir).Load() // as after a restart
	require.NoError(t, err)
	require.Len(t, held.Logins, 1)
	assert.Equal(t, "three", held.Logins[0].Password)

	assert.True(t, keep(list(time.Now().Add(time.Hour), "a Mac's clock was fast")))
	assert.True(t, keep(list(at.Add(2*time.Hour))), "the owner removed them")
	held, err = s.Load()
	require.NoError(t, err)
	assert.Empty(t, held.Logins)
	info, err := os.Stat(path)
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o600), info.Mode().Perm())
	require.NoError(t, s.Remove())
	require.NoError(t, s.Remove())
	assert.NoFileExists(t, path)
}

func TestADamagedFileIsSaidWithoutItsWords(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "list.json")
	require.NoError(t, os.WriteFile(path, []byte(`{"at":"2026-12-25T10:00:00Z","logins":[{"password":987654}]}`), 0o600))
	_, err := New(dir).Load()
	require.Error(t, err)
	assert.NotContains(t, err.Error(), "987654")
}

// Validates: FR-1726
func TestWhereASignInFills(t *testing.T) {
	for _, tc := range []struct {
		site, address string
		want          bool
	}{
		{"example.com", "https://example.com/in", true},
		{"example.com", "https://login.example.com:8443/", true},
		{"access.example.com", "https://login.example.com/", true},
		{"example.com", "http://example.com/", false},
		{"example.com", "https://example.com.evil.net/", false},
		{"example.com", "https://notexample.com/", false},
		{"example.com", "https://example.com@evil.net/", false},
		{"github.io", "https://someone.github.io/", false},
		{"github.io", "https://github.io/", true},
		{"one.github.io", "https://two.github.io/", false},
		{"co.uk", "https://shop.co.uk/", false},
		{"10.0.0.1", "https://10.0.0.1/", true},
		{"10.0.0.1", "https://9.0.0.1/", false},
		{"example.com", "about:blank", false},
		{"", "https://example.com/", false},
	} {
		assert.Equal(t, tc.want, Fills(tc.site, tc.address), "%s on %s", tc.site, tc.address)
	}
	assert.Equal(t, "example.com", Site("https://www.Example.com/login"))
	assert.Equal(t, "example.com", Site("example.com"))
}

// RFC 6238's own test values.
// Validates: FR-1727
func TestCodes(t *testing.T) {
	const sha1Secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
	const sha256Secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA"
	s := New(filepath.Join(t.TempDir(), "x"))
	for _, tc := range []struct {
		otp, want string
		at        int64
	}{
		{"otpauth://totp/x?secret=" + sha1Secret + "&digits=8", "94287082", 59},
		{"otpauth://totp/x?secret=" + sha1Secret + "&digits=8", "07081804", 1111111109},
		{"otpauth://totp/x?secret=" + sha256Secret + "&digits=8&algorithm=SHA256", "46119246", 59},
		{"otpauth://totp/x?secret=" + sha1Secret, "287082", 59},
	} {
		code, _, err := s.Code(agentproto.Login{OTP: tc.otp}, time.Unix(tc.at, 0))
		require.NoError(t, err)
		assert.Equal(t, tc.want, code)
	}
	l, at := agentproto.Login{Site: "a.example", OTP: "otpauth://totp/x?secret=" + sha1Secret}, time.Unix(65, 0)
	s.UsedCode(l, at)
	assert.NotContains(t, fmt.Sprint(s.used), sha1Secret, "kept only as a hash")
	code, next, err := s.Code(l, at)
	require.NoError(t, err)
	assert.Empty(t, code, "a code is typed once")
	assert.Equal(t, 25*time.Second, next)
	require.NoError(t, s.Remove())
	assert.Empty(t, s.used, "nothing stays of removed sign-ins")
	for _, bad := range []string{"", "otpauth://hotp/x?secret=" + sha1Secret, "otpauth://totp/x", "otpauth://totp/x?secret=1", "otpauth://totp/x?secret=" + sha1Secret + "&digits=99"} {
		_, _, err := s.Code(agentproto.Login{OTP: bad}, at)
		require.ErrorIs(t, err, ErrNoGenerator, bad)
	}
}

// A write cut short leaves its own file with every password; removing the sign-ins takes that too.
// Validates: FR-1729
func TestRemoveLeavesNoHalfWrittenList(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "logins")
	s := New(dir)
	_, err := s.Replace(&agentproto.Logins{At: time.Now(), Logins: []agentproto.Login{{Site: "example.com", Password: "pretend-1234"}}})
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(dir, ".list.json.1234"), []byte("pretend-1234"), 0o600))
	require.NoError(t, s.Remove())
	assert.NoFileExists(t, filepath.Join(dir, ".list.json.1234"))
}
