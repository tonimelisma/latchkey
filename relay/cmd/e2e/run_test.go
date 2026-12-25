package main

import (
	"errors"
	"slices"
	"strings"
	"testing"
)

// repoMap is the repository's path map, seen from this package's folder.
const repoMap = "../../e2e/capabilities.json"

// fakeChecks swaps the checks `e2e run` starts for ones that record their names.
func fakeChecks(t *testing.T, failing string) *[]string {
	t.Helper()
	var ran []string
	oldLinux, oldMac := linuxChecks, macChecks
	t.Cleanup(func() { linuxChecks, macChecks = oldLinux, oldMac })
	linuxChecks = map[string]func() error{}
	for _, name := range []string{"relay", "linux", "browser-container"} {
		linuxChecks[name] = func() error {
			ran = append(ran, name)
			if name == failing {
				return errors.New("it failed")
			}
			return nil
		}
	}
	macChecks = func(checks []string, derivedData string) error {
		ran = append(ran, "mac "+strings.Join(checks, ",")+" "+derivedData)
		return nil
	}
	return &ran
}

// Spec 016 FR-1610: `make -C relay e2e` runs the checks the change selects on one runner, the
// same way in a session and in CI.
// Validates: FR-1610
func TestRunStartsTheSelectedChecksOfItsRunner(t *testing.T) {
	for _, tc := range []struct {
		name string
		args []string
		want []string
	}{
		{"a relay change, on Linux", []string{"-files", "relay/cmd/relay/main.go"}, []string{"relay"}},
		{"a Linux program change", []string{"-files", "linux/cmd/latchkey/main.go"}, []string{"browser-container", "linux"}},
		{"a shared path selects both", []string{"-files", "relay/internal/hub/hub.go"}, []string{"browser-container", "linux", "relay"}},
		{"nothing for Linux in a Mac change", []string{"-files", "macos/App/Files/Files.swift"}, nil},
		{"the Mac's checks with its build", []string{"-files", "macos/App/Files/Files.swift", "-runner", "mac", "-derived-data", "/dd"}, []string{"mac core,files /dd"}},
		{"nothing for the Mac in a relay change", []string{"-files", "relay/cmd/relay/main.go", "-runner", "mac"}, nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ran := fakeChecks(t, "")
			if err := runCmd(append([]string{"-map", repoMap}, tc.args...)); err != nil {
				t.Fatal(err)
			}
			got := slices.Sorted(slices.Values(*ran))
			if !slices.Equal(got, tc.want) {
				t.Errorf("ran %q, want %q", got, tc.want)
			}
		})
	}
}

func TestRunRunsEveryCheckAndFailsWhenOneFailed(t *testing.T) {
	ran := fakeChecks(t, "linux")
	err := runCmd([]string{"-map", repoMap, "-files", "relay/internal/hub/hub.go"})
	if err == nil || !strings.Contains(err.Error(), "linux: it failed") {
		t.Fatalf("err = %v", err)
	}
	if len(*ran) != 3 {
		t.Errorf("ran %q, want every check", *ran)
	}
}

func TestRunRefusesAnUnknownRunner(t *testing.T) {
	fakeChecks(t, "")
	if err := runCmd([]string{"-runner", "windows"}); err == nil {
		t.Fatal("no error")
	}
}
