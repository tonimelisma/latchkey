package main

import (
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"strings"
	"testing"

	"github.com/tonimelisma/latchkey/relay/internal/intake"
)

// Spec 014 FR-1425: the intake is this repository's own program, which a fork's developer runs
// for themselves: it says what it needs before it starts, and its health check reads a running
// intake on its port.
// Validates: FR-1425
func TestTheIntakeProgramRunsForAnyDeveloper(t *testing.T) {
	t.Setenv("DEVELOPER_TOKEN", "")
	t.Setenv("DEVELOPER_TOKEN_FILE", "")
	if err := run(); err == nil || !strings.Contains(err.Error(), "DEVELOPER_TOKEN") {
		t.Fatalf("without a token: %v", err)
	}

	in, err := intake.Open(filepath.Join(t.TempDir(), "intake.db"), intake.Options{
		DeveloperToken: "0123456789abcdef0123456789abcdef-a-fork",
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = in.Close() })
	srv := httptest.NewServer(in.Handler())
	t.Cleanup(srv.Close)
	u, err := url.Parse(srv.URL)
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("PORT", u.Port())
	if got := healthcheck(); got != 0 {
		t.Fatalf("the health check of a running intake: %d", got)
	}
	srv.Close()
	if got := healthcheck(); got == 0 {
		t.Fatal("the health check passed with no intake running")
	}
}
