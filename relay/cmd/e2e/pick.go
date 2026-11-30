package main

import (
	"context"
	"flag"
	"fmt"
	"os/exec"
	"sort"
	"strings"

	"github.com/tonimelisma/latchkey/relay/internal/evals"
)

// pickCmd prints what the changed files select (FR-1500), without running anything: a try of
// what `e2e run` would run.
func pickCmd(args []string) error {
	fs := flag.NewFlagSet("pick", flag.ContinueOnError)
	base, mapPath, files := selectionFlags(fs)
	if err := fs.Parse(args); err != nil {
		return err
	}
	_, err := selectedChecks(*mapPath, *base, *files)
	return err
}

// selectionFlags declares the flags that say which files changed: -base, -map and -files.
func selectionFlags(fs *flag.FlagSet) (base, mapPath, files *string) {
	base = fs.String("base", "", "git ref to compare with (the pull request's base); empty: select everything")
	mapPath = fs.String("map", "e2e/capabilities.json", "the path map")
	files = fs.String("files", "", "comma-separated changed files instead of git (for a try)")
	return base, mapPath, files
}

// selectedChecks returns, and prints, what the changed files select: the files given, else the
// diff of base...HEAD, else everything (pushes to main).
func selectedChecks(mapPath, base, files string) (evals.Selection, error) {
	m, err := evals.LoadMap(mapPath)
	if err != nil {
		return evals.Selection{}, err
	}
	var changed []string
	switch {
	case files != "":
		changed = strings.Split(files, ",")
	case base != "":
		top, err := exec.CommandContext(context.Background(), "git", "rev-parse", "--show-toplevel").Output()
		if err != nil {
			return evals.Selection{}, fmt.Errorf("git: %w", err)
		}
		out, err := exec.CommandContext(context.Background(), "git", "-C", strings.TrimSpace(string(top)), //nolint:gosec // a ref from the workflow, passed as one argument
			"diff", "--name-only", base+"...HEAD").Output()
		if err != nil {
			return evals.Selection{}, fmt.Errorf("git diff %s...HEAD: %w", base, err)
		}
		changed = strings.Fields(string(out))
	default:
		changed = []string{"relay/e2e/capabilities.json"} // a shared path: everything (pushes to main)
	}
	sel := m.Select(changed)
	fmt.Printf("changed files: %d\ncapabilities: %s\n", len(changed), strings.Join(sel.Capabilities, ", "))
	for _, r := range []string{"linux", "mac"} {
		fmt.Printf("%s checks: %s\n", r, orNone(sel.Checks[r]))
	}
	names := make([]string, 0, len(sel.Skipped))
	for n := range sel.Skipped {
		names = append(names, n)
	}
	sort.Strings(names)
	for _, n := range names {
		fmt.Printf("skipped on GitHub, weekly run only: %s (%s)\n", n, sel.Skipped[n])
	}
	return sel, nil
}

func orNone(s []string) string {
	if len(s) == 0 {
		return "none"
	}
	return strings.Join(s, ", ")
}
