// Package logins holds the owner's sign-ins on a server with the browser on, as the Mac sent them
// (docs/design/linux-browser.md): one plain file of this account's own, replaced whole by each newer
// list, in a folder of its own.
package logins

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"time"

	"golang.org/x/net/publicsuffix"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// Store is the folder. Whatever is in it can hold passwords: a write cut short leaves its own file there.
type Store struct {
	dir string

	mu   sync.Mutex
	used map[string]bool // codes typed already, by sign-in and time step
}

// New is the store in the folder dir; nothing is read or written yet.
func New(dir string) *Store { return &Store{dir: dir, used: map[string]bool{}} }

func (s *Store) list() string { return filepath.Join(s.dir, "list.json") }

// Load is the list, nil when there has never been one.
func (s *Store) Load() (*agentproto.Logins, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.load()
}

func (s *Store) load() (*agentproto.Logins, error) {
	data, err := os.ReadFile(s.list())
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil //nolint:nilnil // no list yet is an ordinary state, told apart from an unreadable one
	}
	if err != nil {
		return nil, err
	}
	var l agentproto.Logins
	if err := json.Unmarshal(data, &l); err != nil {
		return nil, errors.New("the sign-ins file is damaged") // the JSON error can quote a value
	}
	return &l, nil
}

// Replace keeps the list instead of the one held, unless that one is newer: an account can have two
// Macs, and one that was away comes back with an old list. A held list from the future (a Mac's clock
// was wrong) stops none. It says whether the list was kept.
func (s *Store) Replace(l *agentproto.Logins) (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	held, err := s.load()
	if err == nil && held != nil && (l.At.Before(held.At) && !held.At.After(time.Now()) || reflect.DeepEqual(l, held)) {
		return false, nil
	}
	data, err := json.Marshal(l)
	if err != nil {
		return false, err
	}
	if err := os.MkdirAll(s.dir, 0o700); err != nil {
		return false, err
	}
	return true, config.WriteAtomic(s.list(), data, 0o600)
}

// Remove forgets every sign-in: the server was removed from the account, or its browser turned off.
func (s *Store) Remove() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	clear(s.used)
	return os.RemoveAll(s.dir)
}

// Code is the sign-in's current code. Each is given once: a site refuses one typed twice. next is how
// long until a new one when this one was used.
func (s *Store) Code(l agentproto.Login, now time.Time) (code string, next time.Duration, err error) {
	t, err := parseTOTP(l.OTP)
	if err != nil {
		return "", 0, err
	}
	step := now.Unix() / t.period
	s.mu.Lock()
	used := s.used[codeKey(l, step)]
	s.mu.Unlock()
	if used {
		return "", time.Unix((step+1)*t.period, 0).Sub(now), nil
	}
	return t.code(step), 0, nil
}

// UsedCode notes that the code for now was typed.
func (s *Store) UsedCode(l agentproto.Login, now time.Time) {
	t, err := parseTOTP(l.OTP)
	if err != nil {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.used[codeKey(l, now.Unix()/t.period)] = true
}

// codeKey holds the generator's secret only as a hash: the key outlives the list.
func codeKey(l agentproto.Login, step int64) string {
	return fmt.Sprintf("%s\n%s\n%x\n%d", l.Site, l.User, sha256.Sum256([]byte(l.OTP)), step)
}

// Site is the host of what someone wrote as a site, as sign-ins are saved: "https://www.a.com/x" is
// a.com.
func Site(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	if !strings.Contains(s, "://") {
		s = "https://" + s
	}
	u, err := url.Parse(s)
	if err != nil {
		return ""
	}
	return strings.TrimPrefix(strings.TrimSuffix(u.Hostname(), "."), "www.")
}

// Fills reports whether a sign-in saved for site may be typed on a page at address: an https page on
// that very host or on the same registered site. A site under which anyone can have a page
// (github.io) covers only itself, never its customers; so does an IP address.
func Fills(site, address string) bool {
	u, err := url.Parse(address)
	if err != nil || u.Scheme != "https" {
		return false
	}
	host := strings.TrimSuffix(strings.ToLower(u.Hostname()), ".")
	site = strings.ToLower(site)
	if site == "" || host == "" {
		return false
	}
	if host == site {
		return true
	}
	mine := registered(site)
	return mine != "" && registered(host) == mine
}

func registered(host string) string {
	if net.ParseIP(host) != nil {
		return ""
	}
	r, err := publicsuffix.EffectiveTLDPlusOne(host)
	if err != nil {
		return ""
	}
	return r
}
