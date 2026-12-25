package logins

import (
	"crypto/hmac"
	"crypto/sha1" //nolint:gosec // RFC 6238's default, chosen by the sites
	"crypto/sha256"
	"crypto/sha512"
	"encoding/base32"
	"encoding/binary"
	"errors"
	"fmt"
	"hash"
	"net/url"
	"strconv"
	"strings"
)

// totp is a code generator (RFC 6238), as an otpauth://totp/ address describes it.
type totp struct {
	secret []byte
	digits int
	period int64
	hash   func() hash.Hash
}

// ErrNoGenerator: the sign-in has no code generator Latchkey can use.
var ErrNoGenerator = errors.New("no code generator")

func parseTOTP(address string) (totp, error) {
	u, err := url.Parse(address)
	if err != nil || !strings.EqualFold(u.Scheme, "otpauth") || !strings.EqualFold(u.Host, "totp") {
		return totp{}, ErrNoGenerator
	}
	q := map[string]string{}
	for k, v := range u.Query() {
		q[strings.ToLower(k)] = v[0]
	}
	t := totp{digits: 6, period: 30, hash: sha1.New}
	secret := strings.ToUpper(strings.NewReplacer(" ", "", "-", "", "=", "").Replace(q["secret"]))
	if t.secret, err = base32.StdEncoding.WithPadding(base32.NoPadding).DecodeString(secret); err != nil || len(t.secret) == 0 {
		return totp{}, ErrNoGenerator
	}
	if s := q["digits"]; s != "" {
		if t.digits, err = strconv.Atoi(s); err != nil {
			return totp{}, ErrNoGenerator
		}
	}
	if s := q["period"]; s != "" {
		if t.period, err = strconv.ParseInt(s, 10, 64); err != nil {
			return totp{}, ErrNoGenerator
		}
	}
	switch strings.ToUpper(q["algorithm"]) {
	case "", "SHA1":
	case "SHA256":
		t.hash = sha256.New
	case "SHA512":
		t.hash = sha512.New
	default:
		return totp{}, ErrNoGenerator
	}
	if t.digits < 6 || t.digits > 10 || t.period < 1 {
		return totp{}, ErrNoGenerator
	}
	return t, nil
}

func (t totp) code(step int64) string {
	m := hmac.New(t.hash, t.secret)
	_ = binary.Write(m, binary.BigEndian, step)
	sum := m.Sum(nil)
	at := sum[len(sum)-1] & 0x0f
	v := uint64(binary.BigEndian.Uint32(sum[at:at+4]) & 0x7fffffff)
	mod := uint64(1)
	for range t.digits {
		mod *= 10
	}
	return fmt.Sprintf("%0*d", t.digits, v%mod)
}
