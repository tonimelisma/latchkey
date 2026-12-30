// Package handover lets a new version of the program take over what the running one holds, so that an update stops no
// command (ADR 0289). The program replaces itself in place: the process, and with it its children, its control group and
// its open files, stays. What only its memory held goes to the new version in a file that never reaches the disk,
// since it holds what commands printed.
package handover

import (
	"context"
	"encoding/json"
	"os/exec"
	"strconv"
	"strings"
	"time"
)

const (
	// Format is what State looks like. A version takes over only from one with the same.
	Format = 1
	// FormatCommand is the argument with which the program prints its Format.
	FormatCommand = "handover-format"
	// variable names the open file with the state, for the program that takes over.
	variable = "LATCHKEY_HANDOVER"
)

// State is what one version gives the next.
type State struct {
	Format  int             `json:"format"`
	From    string          `json:"from"` // the version that gives it
	Shell   json.RawMessage `json:"shell,omitempty"`
	Browser json.RawMessage `json:"browser,omitempty"`
}

// Takes reports whether the program at path takes over from this one: a version from before that, or one with another
// format, doesn't.
func Takes(ctx context.Context, path string) bool {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, path, FormatCommand).Output() //nolint:gosec // Latchkey's own program, whose signature was checked
	return err == nil && strings.TrimSpace(string(out)) == strconv.Itoa(Format)
}
