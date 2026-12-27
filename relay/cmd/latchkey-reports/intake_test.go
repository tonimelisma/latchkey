package main

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/tonimelisma/latchkey/relay/internal/intake"
	"github.com/tonimelisma/latchkey/relay/reports"
)

// stdout runs f and returns what it printed.
func stdout(t *testing.T, f func() error) string {
	t.Helper()
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	was := os.Stdout
	os.Stdout = w
	got := make(chan []byte)
	go func() { b, _ := io.ReadAll(r); got <- b }()
	ferr := f()
	os.Stdout = was
	_ = w.Close()
	out := <-got
	if ferr != nil {
		t.Fatalf("%v\n%s", ferr, out)
	}
	return string(out)
}

// Spec 014 SC-1404: the developer's command lists, opens and deletes reports against a real
// intake, with no user's machine or relay involved; nothing is kept once deleted.
// Validates: SC-1404
func TestTheDevelopersCommandListsOpensAndDeletes(t *testing.T) {
	pub, priv, err := reports.GenerateKey()
	if err != nil {
		t.Fatal(err)
	}
	pk, err := reports.PublicKey(pub)
	if err != nil {
		t.Fatal(err)
	}
	token := "0123456789abcdef0123456789abcdef-developer"
	in, err := intake.Open(filepath.Join(t.TempDir(), "intake.db"), intake.Options{DeveloperToken: token, WorkBits: 4})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = in.Close() })
	srv := httptest.NewServer(in.Handler())
	t.Cleanup(srv.Close)
	send := func(body []byte) {
		t.Helper()
		hour := reports.Hour(time.Now())
		req, err := http.NewRequestWithContext(t.Context(), http.MethodPost, srv.URL+"/v1/reports", bytes.NewReader(body))
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("Latchkey-Work-Hour", hour)
		req.Header.Set("Latchkey-Work-Nonce", strconv.FormatUint(reports.Prove(body, hour, 4), 10))
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		_ = resp.Body.Close()
		if resp.StatusCode != http.StatusAccepted {
			t.Fatalf("the intake answered %s", resp.Status)
		}
	}
	report, err := reports.Seal(pk, reports.Report{Format: 3, Summary: "the cart page's checkout did nothing", Details: "d"})
	if err != nil {
		t.Fatal(err)
	}
	send(report)

	t.Setenv("LATCHKEY_INTAKE_URL", srv.URL)
	t.Setenv("LATCHKEY_INTAKE_TOKEN", token)
	t.Setenv("LATCHKEY_REPORTS_KEY", priv)
	t.Setenv("TMPDIR", t.TempDir())

	var listed []opened
	if err := json.Unmarshal([]byte(stdout(t, func() error { return run([]string{"list"}) })), &listed); err != nil {
		t.Fatal(err)
	}
	if len(listed) != 1 || !strings.Contains(string(mustJSON(t, listed[0].Report)), "checkout did nothing") {
		t.Fatalf("list: the problem report alone, opened: %+v", listed)
	}
	folder := strings.TrimSpace(stdout(t, func() error { return run([]string{"show", listed[0].ID}) }))
	if b, err := os.ReadFile(filepath.Join(folder, "report.json")); err != nil || !strings.Contains(string(b), "checkout did nothing") {
		t.Fatalf("show: %v %s", err, b)
	}

	stdout(t, func() error { return run([]string{"delete", listed[0].ID}) })
	if got := strings.TrimSpace(stdout(t, func() error { return run([]string{"list"}) })); got != "[]" {
		t.Fatalf("after delete, list: %s", got)
	}
}

func mustJSON(t *testing.T, v any) []byte {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	return b
}
