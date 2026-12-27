package main

import (
	"bytes"
	"context"
	"log/slog"
	"os"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/internal/diag"
)

// FR-219: `relay profile …` beside the running relay writes the profile to standard output and
// exits 0; a mistyped command exits 2 with the usage, and no running relay exits 1 saying so.
// Validates: FR-219
func TestProfileCommand(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "lkprof") // a socket path macOS's 104 bytes allow
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	getenv := func(k string) string { return map[string]string{"DATA_DIR": dir}[k] }
	run := func(args ...string) (int, string, string) {
		var out, errOut bytes.Buffer
		code := profileCommand(args, getenv, &out, &errOut)
		return code, out.String(), errOut.String()
	}

	code, _, errOut := run("goroutines")
	assert.Equal(t, 1, code)
	assert.Contains(t, errOut, "is the relay running")

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go diag.ServeProfiles(ctx, profileSocket(dir), slog.New(slog.DiscardHandler))
	require.Eventually(t, func() bool { code, _, _ := run("goroutines"); return code == 0 }, 5*time.Second, 20*time.Millisecond)

	code, out, errOut := run("goroutines")
	assert.Equal(t, 0, code, errOut)
	assert.Contains(t, out, "goroutine ")
	code, out, errOut = run("cpu", "1")
	assert.Equal(t, 0, code, errOut)
	assert.True(t, bytes.HasPrefix([]byte(out), []byte{0x1f, 0x8b}), "a pprof file")

	for _, args := range [][]string{{}, {"cpu", "0"}, {"cpu", "301"}, {"heap", "5"}, {"cpu", "1", "2"}} {
		code, out, errOut = run(args...)
		assert.Equal(t, 2, code, "%v", args)
		assert.Empty(t, out)
		assert.NotEmpty(t, errOut)
	}
	code, _, errOut = run("threads")
	assert.Equal(t, 1, code)
	assert.Contains(t, errOut, "cpu, heap or goroutines")
}
