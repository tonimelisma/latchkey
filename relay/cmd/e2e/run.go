package main

import (
	"errors"
	"flag"
	"fmt"
	"strings"
)

// The checks `e2e run` starts: each runner's, by check name (relay/e2e/capabilities.json). Tests
// swap them.
var (
	linuxChecks = map[string]func() error{
		"relay": func() error { return relayCmd(nil) },
		"linux": func() error { return linuxCmd(nil) },

		"browser-container": func() error { return browserCmd(nil) },
	}
	macChecks = func(checks []string, derivedData string) error {
		args := []string{"-checks", strings.Join(checks, ",")}
		if derivedData != "" {
			args = append(args, "-derived-data", derivedData)
		}
		return macCmd(args)
	}
)

// runCmd runs the checks the changed files select on one runner (spec 015 FR-1500, spec 016
// FR-1610): `make -C relay e2e` in a session and in CI. linux: the relay's own tools and the
// Linux program, each run even when one before it failed; mac: the Mac app's real tools on
// GitHub's throwaway Mac runner.
func runCmd(args []string) error {
	fs := flag.NewFlagSet("run", flag.ContinueOnError)
	base, mapPath, files := selectionFlags(fs)
	runner := fs.String("runner", "linux", "linux (the relay and the Linux program) or mac (the Mac app, on GitHub's Mac runner)")
	derived := fs.String("derived-data", "", "for -runner mac: xcodebuild's derived data with a build-for-testing")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *runner != "linux" && *runner != "mac" {
		return fmt.Errorf("-runner %q: linux or mac", *runner)
	}
	sel, err := selectedChecks(*mapPath, *base, *files)
	if err != nil {
		return err
	}
	checks := sel.Checks[*runner]
	if len(checks) == 0 {
		step("no %s check selected; nothing to run", *runner)
		return nil
	}
	if *runner == "mac" {
		step("the Mac app's checks: %s", strings.Join(checks, ", "))
		return macChecks(checks, *derived)
	}
	var errs []error
	for _, name := range checks {
		check := linuxChecks[name]
		if check == nil {
			errs = append(errs, fmt.Errorf("no linux check %q", name))
			continue
		}
		step("the %s check", name)
		if err := check(); err != nil {
			errs = append(errs, fmt.Errorf("%s: %w", name, err))
		}
	}
	return errors.Join(errs...)
}
