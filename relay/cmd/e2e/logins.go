package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/e2e"
	"github.com/tonimelisma/latchkey/relay/internal/testagent"
)

// shopSite is a site with accounts that only the check's servers can reach.
const shopSite = "shop.test"

// shop asks for a password over https, with the form in a frame of its sign-in host, as real sites
// do. The password can change.
type shop struct {
	server *http.Server
	port   int
	ca     []byte

	mu       sync.Mutex
	password string
}

func newShop(ctx context.Context) (*shop, error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, err
	}
	t := &x509.Certificate{
		SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "Latchkey check"}, DNSNames: []string{"*." + shopSite},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(24 * time.Hour),
		KeyUsage: x509.KeyUsageDigitalSignature | x509.KeyUsageCertSign, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		IsCA: true, BasicConstraintsValid: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, t, t, &key.PublicKey, key)
	if err != nil {
		return nil, err
	}
	l, err := (&net.ListenConfig{}).Listen(ctx, "tcp", "0.0.0.0:0")
	if err != nil {
		return nil, err
	}
	s := &shop{port: l.Addr().(*net.TCPAddr).Port, ca: der}
	s.server = &http.Server{
		Handler: s.pages(), ReadHeaderTimeout: 10 * time.Second,
		TLSConfig: &tls.Config{MinVersion: tls.VersionTLS12, Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}}},
	}
	go func() { _ = s.server.ServeTLS(l, "", "") }()
	return s, nil
}

func (s *shop) close() { _ = s.server.Close() }

func (s *shop) change(password string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.password = password
}

func (s *shop) pages() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		_, _ = fmt.Fprintf(w, `<title>Shop</title><iframe width=500 height=300 src="https://login.shop.test:%d/form"></iframe>`, s.port)
	})
	mux.HandleFunc("GET /form", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		_, _ = io.WriteString(w, `<form method=post action=/in><input name=user aria-label="User name"><input name=password type=password aria-label="Password"><button>Go on</button></form>`)
	})
	mux.HandleFunc("POST /in", func(w http.ResponseWriter, r *http.Request) {
		s.mu.Lock()
		defer s.mu.Unlock()
		if r.PostFormValue("user") == "sam" && r.PostFormValue("password") == s.password {
			_, _ = io.WriteString(w, "Welcome back, sam")
			return
		}
		_, _ = io.WriteString(w, "Wrong password")
	})
	return mux
}

// policies is a folder that makes a server's own Chromium trust the shop's certificate, so the
// browser is checked as an owner has it.
func (s *shop) policies(dir string) (string, error) {
	managed := filepath.Join(dir, "policies", "managed")
	if err := os.MkdirAll(managed, 0o755); err != nil { //nolint:gosec // the server's owner reads it
		return "", err
	}
	data, err := json.Marshal(map[string]any{"CACertificates": []string{base64.StdEncoding.EncodeToString(s.ca)}})
	if err != nil {
		return "", err
	}
	return filepath.Dir(managed) + "/.", os.WriteFile(filepath.Join(managed, "check.json"), data, 0o644) //nolint:gosec // same
}

// logins: a Mac that comes online gives the server its passwords; a changed one works with the Mac off;
// Files doesn't read them; they go when the browser is turned off; and a new server gets the list by
// itself.
// Validates: SC-1702, SC-1703, FR-1729, FR-1730
func (c *browserCheck) logins(o *owner, s *shop) error {
	text, err := c.use("logins_find", map[string]any{})
	if err != nil {
		return err
	}
	if !strings.Contains(text, "holds no sign-ins yet") {
		return fmt.Errorf("sign-ins before any Mac was online:\n%s", text)
	}
	step("a pretend Mac hands over its sign-ins, then a changed password, and goes off")
	mac, err := c.mac(o)
	if err != nil {
		return err
	}
	conn, err := c.handOver(mac, "first-pretend-pw", time.Now())
	if err != nil {
		return err
	}
	if err := c.signIn(s, "first-pretend-pw"); err != nil {
		return err
	}
	if err := conn.Send(c.ctx, list("second-pretend-pw", time.Now().Add(time.Minute))); err != nil {
		return err
	}
	time.Sleep(time.Second) // nothing tells the Mac that the server has it
	_ = conn.Close()
	if err := c.signIn(s, "second-pretend-pw"); err != nil {
		return fmt.Errorf("with the Mac off: %w", err)
	}

	step("Files doesn't read the sign-ins; turned off, the browser and the sign-ins are gone")
	const file = "/home/sam/.local/share/latchkey/logins/list.json"
	text, isErr, err := c.call("files_read", map[string]any{"path": file})
	if err != nil || !isErr || strings.Contains(text, "second-pretend-pw") {
		return fmt.Errorf("files_read of the sign-ins: %w %q", err, text)
	}
	if out, err := c.asOwner("test -s " + file + " && latchkey browser off"); err != nil {
		return fmt.Errorf("latchkey browser off: %w\n%s", err, out)
	}
	if err := c.offers(false); err != nil {
		return err
	}
	if out, err := c.asOwner("for i in $(seq 50); do test -e " + file + " || pgrep -f 'type=[r]enderer' >/dev/null || exit 0; sleep 0.2; done; exit 1"); err != nil {
		return fmt.Errorf("the sign-ins or the browser stayed: %w\n%s", err, out)
	}

	step("turned on again it needs no code, and a new server with --browser gets the list without touching the Mac")
	if conn, err = mac.Dial(c.ctx); err != nil {
		return err
	}
	defer func() { _ = conn.Close() }()
	if out, err := c.asOwner("latchkey browser on"); err != nil || strings.Contains(out, "enter the code") {
		return fmt.Errorf("latchkey browser on, approved before: %w\n%s", err, out)
	}
	if err := c.waitAsked(conn); err != nil {
		return err
	}
	if err := c.server("second"); err != nil {
		return err
	}
	if err := c.chromium(); err != nil {
		return err
	}
	if err := c.install(o, c.releaseURL, "second", "--browser"); err != nil {
		return err
	}
	if err := c.waitAsked(conn); err != nil {
		return err
	}
	if err := conn.Send(c.ctx, list("second-pretend-pw", time.Now())); err != nil {
		return err
	}
	c.machine = "second"
	return c.signIn(s, "second-pretend-pw")
}

func (c *browserCheck) mac(o *owner) (*testagent.Agent, error) {
	code, err := o.browser.PairCode(o.relay.Base, "Pretend Mac")
	if err != nil {
		return nil, err
	}
	mac := testagent.New("ws"+strings.TrimPrefix(o.relay.Base, "http")+"/agent/v1", "")
	mac.Features = []string{agentproto.FeatureLogins}
	mac.DeviceID, err = e2e.ExchangePairingCode(c.ctx, o.relay.Base, code, mac.PublicKeyDER(), "Pretend Mac")
	return mac, err
}

// handOver connects the Mac and answers the relay's question, as the app does.
func (c *browserCheck) handOver(mac *testagent.Agent, password string, at time.Time) (*testagent.Conn, error) {
	conn, err := mac.Dial(c.ctx)
	if err != nil {
		return nil, err
	}
	if err := c.waitAsked(conn); err != nil {
		return nil, err
	}
	return conn, conn.Send(c.ctx, list(password, at))
}

func (c *browserCheck) waitAsked(conn *testagent.Conn) error {
	select {
	case <-conn.Wanted:
		return nil
	case <-time.After(30 * time.Second):
		return errors.New("the relay never asked the Mac for its sign-ins")
	}
}

func list(password string, at time.Time) *agentproto.Logins {
	return &agentproto.Logins{At: at, Logins: []agentproto.Login{{Title: "Shop", Site: shopSite, User: "sam", Password: password}}}
}

// signIn does what Claude does: finds the sign-in, reads the page, has the user name and the
// password typed, and reads what the site says.
func (c *browserCheck) signIn(s *shop, password string) error {
	s.change(password)
	var text string
	var err error
	for range 50 { // the list travels Mac, relay, server
		if text, err = c.use("logins_find", map[string]any{"site": shopSite}); err != nil {
			return err
		}
		if strings.Contains(text, "- "+shopSite+" — sam") {
			break
		}
		time.Sleep(200 * time.Millisecond)
	}
	if !strings.Contains(text, "- "+shopSite+" — sam") || strings.Contains(text, password) {
		return fmt.Errorf("logins_find:\n%s", text)
	}
	page, err := c.use("browser_look", map[string]any{"url": fmt.Sprintf("https://www.shop.test:%d/", s.port)})
	if err != nil {
		return err
	}
	name := regexp.MustCompile(`Page (p\w+):`).FindStringSubmatch(page)
	refs := map[string]string{}
	for _, label := range []string{"User name", "Password", "Go on"} {
		m := regexp.MustCompile(`\[(\w+)\] [^\n]*` + label).FindStringSubmatch(page)
		if m == nil || name == nil {
			return fmt.Errorf("no %s on the page:\n%s", label, page)
		}
		refs[label] = m[1]
	}
	if _, err := c.use("logins_fill", map[string]any{"page": name[1], "field": refs["User name"], "fill": "user"}); err != nil {
		return err
	}
	text, err = c.use("logins_fill", map[string]any{"page": name[1], "field": refs["Password"], "fill": "password", "press": refs["Go on"]})
	if err != nil {
		return err
	}
	if !strings.Contains(text, "Welcome back, sam") || strings.Contains(text, password) {
		return fmt.Errorf("signing in:\n%s", text)
	}
	return nil
}
