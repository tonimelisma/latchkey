package main

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

// Spec 015 FR-1505: the per-pull-request checks (e2e pick, relay and mac, and linuxcheck) serve
// every page they use themselves: the only addresses in their code are this computer's, the
// Docker host's, and reserved .test names. (The sandbox and the eval run, on the test Mac, are
// not per-pull-request checks.)
// Validates: FR-1505
func TestThePullRequestChecksReachNoRealSite(t *testing.T) {
	files, err := filepath.Glob("*.go")
	if err != nil {
		t.Fatal(err)
	}
	files = append(files, filepath.Join("..", "linuxcheck", "main.go"), filepath.Join("..", "..", "internal", "e2erelay", "e2erelay.go"))
	address := regexp.MustCompile(`(?i)\b(?:https?|wss?)://([a-z0-9.-]+)`)
	local := regexp.MustCompile(`^(?:localhost|127\.0\.0\.1|host\.docker\.internal|[a-z0-9.-]+\.test)$`)
	checked := 0
	for _, f := range files {
		base := filepath.Base(f)
		if strings.HasSuffix(base, "_test.go") || strings.HasPrefix(base, "sandbox") || base == "weekly.go" || base == "send.go" || base == "watch.go" {
			continue
		}
		b, err := os.ReadFile(f) //nolint:gosec // this package's own sources
		if err != nil {
			t.Fatal(err)
		}
		checked++
		for _, m := range address.FindAllStringSubmatch(string(b), -1) {
			if !local.MatchString(strings.ToLower(m[1])) {
				t.Errorf("%s reaches %s", f, m[0])
			}
		}
	}
	if checked < 5 {
		t.Fatalf("only %d files checked", checked)
	}
}
