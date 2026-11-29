// Tests for release.sh's signing key: read from the release Key Vault that
// LATCHKEY_KEYVAULT_RELEASE names, as every other consumer of that vault does
// (docs/development.md, "Maintainer setup"). A stand-in az records what it was asked.
package scripts

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// release runs release.sh with only the given variables and a stand-in az on PATH, and
// returns its stderr and the arguments az was called with.
func release(t *testing.T, env ...string) (stderr, azArgs string) {
	t.Helper()
	bin := t.TempDir()
	log := filepath.Join(bin, "az.log")
	stub := "#!/bin/sh\necho \"$*\" >>" + log + "\nexit 1\n"
	if err := os.WriteFile(filepath.Join(bin, "az"), []byte(stub), 0o755); err != nil {
		t.Fatal(err)
	}
	cmd := exec.CommandContext(t.Context(), "sh", "release.sh")
	cmd.Env = append([]string{"PATH=" + bin + ":/usr/bin:/bin", "HOME=" + t.TempDir()}, env...)
	var errOut strings.Builder
	cmd.Stderr = &errOut
	if err := cmd.Run(); err == nil {
		t.Fatalf("release.sh succeeded; want it to stop before releasing (stderr: %s)", errOut.String())
	}
	got, _ := os.ReadFile(log)
	return errOut.String(), string(got)
}

func TestReleaseNeedsTheReleaseVaultName(t *testing.T) {
	// AZURE_KEY_VAULT is the release workflows' GitHub variable; a local run doesn't read it.
	stderr, az := release(t, "AZURE_KEY_VAULT=old-name")
	if !strings.Contains(stderr, "LATCHKEY_KEYVAULT_RELEASE") {
		t.Errorf("stderr = %q, want it to name LATCHKEY_KEYVAULT_RELEASE", stderr)
	}
	if az != "" {
		t.Errorf("az was called with %q; want no call without a vault name", az)
	}
}

func TestReleaseReadsTheKeyFromTheReleaseVault(t *testing.T) {
	stderr, az := release(t, "LATCHKEY_KEYVAULT_RELEASE=test-vault", "AZURE_KEY_VAULT=old-name")
	if want := "keyvault secret show --vault-name test-vault -n latchkey-server-signing-key"; !strings.Contains(az, want) {
		t.Errorf("az was called with %q, want %q", az, want)
	}
	if !strings.Contains(stderr, "Key Vault test-vault") {
		t.Errorf("stderr = %q, want it to name the vault it tried", stderr)
	}
}
