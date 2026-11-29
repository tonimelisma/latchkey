package main

import (
	"context"
	"fmt"
	"io"
	"path/filepath"
	"strconv"
	"time"

	"github.com/tonimelisma/latchkey/relay/internal/diag"
)

// profileSocket is where the running relay serves its profiles (FR-219): a folder of its own in
// the data folder, so the folder can be the relay user's alone.
func profileSocket(dataDir string) string { return filepath.Join(dataDir, "diag", "profile.sock") }

const profileUsage = `relay profile cpu [seconds]   a CPU profile of the running relay (default 30, at most 300)
relay profile heap            its heap profile
relay profile goroutines      every goroutine's stack, as text
Profiles go to standard output: docker exec latchkey-relay /relay profile cpu 30 > cpu.pprof
`

// profileCommand takes a profile of the relay running beside it (FR-219); it never opens the
// database. 0 done, 1 failed, 2 not a command.
func profileCommand(args []string, getenv func(string) string, stdout, stderr io.Writer) int {
	if len(args) == 0 || len(args) > 2 || (len(args) == 2 && args[0] != diag.ProfileCPU) {
		_, _ = fmt.Fprint(stderr, profileUsage)
		return 2
	}
	var seconds time.Duration
	if len(args) == 2 {
		n, err := strconv.Atoi(args[1])
		if err != nil || n < 1 || n > diag.MaxCPUSeconds {
			_, _ = fmt.Fprintf(stderr, "relay: seconds must be 1 to %d, not %q\n", diag.MaxCPUSeconds, args[1])
			return 2
		}
		seconds = time.Duration(n) * time.Second
	}
	dir := getenv("DATA_DIR")
	if dir == "" {
		_, _ = fmt.Fprintln(stderr, "relay: DATA_DIR is required (it is set in the relay's container)")
		return 1
	}
	if err := diag.FetchProfile(context.Background(), profileSocket(dir), args[0], seconds, stdout); err != nil {
		_, _ = fmt.Fprintln(stderr, "relay:", err)
		return 1
	}
	return 0
}
