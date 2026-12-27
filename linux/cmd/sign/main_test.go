package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// Validates: FR-1060
// The check made of a published release fails for a program whose signature isn't one of the key
// built into installed servers, and for one without a signature.
func TestVerifyRefusesWhatAnInstalledServerWould(t *testing.T) {
	if os.Getenv("SIGN_TEST_FILE") != "" {
		verify("1.0.0", []string{os.Getenv("SIGN_TEST_FILE")})
		return
	}
	file := filepath.Join(t.TempDir(), "latchkey-linux-amd64")
	if err := os.WriteFile(file, []byte("program"), 0o600); err != nil {
		t.Fatal(err)
	}
	for name, sig := range map[string]string{"none": "", "another key's": strings.Repeat("A", 86) + "==\n"} {
		if sig != "" {
			if err := os.WriteFile(file+".sig", []byte(sig), 0o600); err != nil {
				t.Fatal(err)
			}
		}
		cmd := exec.CommandContext(t.Context(), os.Args[0], "-test.run=TestVerifyRefuses") //nolint:gosec // this test itself
		cmd.Env = append(os.Environ(), "SIGN_TEST_FILE="+file)
		if out, err := cmd.CombinedOutput(); err == nil {
			t.Errorf("%s: accepted: %s", name, out)
		}
	}
}

// Validates: FR-1060
func TestAReleaseIsCheckedAfterItIsPublished(t *testing.T) {
	b, err := os.ReadFile("../../scripts/release.sh")
	if err != nil {
		t.Fatal(err)
	}
	s := string(b)
	last := -1
	for _, step := range []string{"gh release create", "gh release download", "shasum -a 256 -c SHA256SUMS", "./cmd/sign verify"} {
		at := strings.Index(s, step)
		if at <= last {
			t.Errorf("release.sh lacks %q, or has it too early", step)
		}
		last = at
	}
}
