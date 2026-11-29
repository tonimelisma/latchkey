package diag_test

import (
	"bytes"
	"context"
	"log/slog"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/internal/diag"
)

type lockedLog struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (l *lockedLog) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.buf.Write(p)
}

func (l *lockedLog) String() string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.buf.String()
}

// FR-218: the running relay writes a line of its own use at every interval: the CPU it used in
// that interval (also as a share of one core) and in all, its goroutines, its memory, and the
// machines connected. A relay that keeps a core busy says so in its log (2026-11-29).
// Validates: FR-218
func TestTheStatsLineSaysWhatTheRelayUses(t *testing.T) {
	log := &lockedLog{}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		diag.LogStats(ctx, slog.New(slog.NewTextHandler(log, nil)), 200*time.Millisecond, func() int { return 2 })
		close(done)
	}()
	// The first line first, so the busy work below is all inside the lines that follow it (the
	// loop could start before LogStats read the clock, 2026-11-29: 149 ms logged of 150).
	lines := func() int { return strings.Count(log.String(), "relay stats") }
	require.Eventually(t, func() bool { return lines() >= 1 }, 5*time.Second, 10*time.Millisecond)
	first := lines()
	// 150 ms of CPU, counted by the process's own clock (a busy machine gives it less per second).
	start := processCPU(t)
	for processCPU(t)-start < 150*time.Millisecond {
	}
	// Then one more line, so every millisecond of it has been logged.
	after := lines()
	require.Eventually(t, func() bool { return lines() > after }, 5*time.Second, 10*time.Millisecond)
	cancel()
	<-done
	lineRE := regexp.MustCompile(`^time=\S+ level=INFO msg="relay stats" cpu_ms=(\d+) cpu_pct=\d+ cpu_total_s=\d+ goroutines=\d+ heap_bytes=\d+ go_bytes=\d+ machines=2$`)
	var logged time.Duration
	n := 0
	for line := range strings.Lines(strings.TrimSpace(log.String())) {
		m := lineRE.FindStringSubmatch(strings.TrimSpace(line))
		require.NotNil(t, m, line)
		n++
		if n <= first {
			continue
		}
		ms, _ := strconv.Atoi(m[1])
		logged += time.Duration(ms) * time.Millisecond
	}
	// Each line gives whole milliseconds, so each may drop up to one.
	assert.GreaterOrEqual(t, logged, 150*time.Millisecond-time.Duration(n-first)*time.Millisecond,
		"the busy work is in the lines")
}

func processCPU(t *testing.T) time.Duration {
	var ru syscall.Rusage
	require.NoError(t, syscall.Getrusage(syscall.RUSAGE_SELF, &ru))
	return time.Duration(ru.Utime.Nano() + ru.Stime.Nano())
}

// shortDir is a folder whose socket path fits the 104 bytes macOS allows.
func shortDir(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "lkdiag")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	return dir
}

// FR-219: on the relay's own server, its operator takes a CPU profile, a heap profile, or the
// goroutines of the running relay; the socket is the relay user's alone, and gone when the relay
// stops.
// Validates: FR-219
func TestProfilesComeFromTheRunningRelaysSocket(t *testing.T) {
	sock := filepath.Join(shortDir(t), "diag", "profile.sock")
	ctx, cancel := context.WithCancel(context.Background())
	served := make(chan struct{})
	go func() { diag.ServeProfiles(ctx, sock, slog.New(slog.DiscardHandler)); close(served) }()
	require.Eventually(t, func() bool {
		return diag.FetchProfile(context.Background(), sock, "goroutines", 0, &bytes.Buffer{}) == nil
	}, 5*time.Second, 20*time.Millisecond)
	folder, err := os.Stat(filepath.Dir(sock))
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o700), folder.Mode().Perm(), "only the relay's own user may reach the socket")
	info, err := os.Stat(sock)
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o600), info.Mode().Perm())

	var goroutines bytes.Buffer
	require.NoError(t, diag.FetchProfile(context.Background(), sock, "goroutines", 0, &goroutines))
	assert.Contains(t, goroutines.String(), "diag.ServeProfiles", "every goroutine's stack, as text")

	var heap bytes.Buffer
	require.NoError(t, diag.FetchProfile(context.Background(), sock, "heap", 0, &heap))
	assert.True(t, bytes.HasPrefix(heap.Bytes(), []byte{0x1f, 0x8b}), "a pprof file (gzip)")

	var cpu bytes.Buffer
	start := time.Now()
	require.NoError(t, diag.FetchProfile(context.Background(), sock, "cpu", time.Second, &cpu))
	assert.GreaterOrEqual(t, time.Since(start), time.Second, "profiled for the time asked")
	assert.True(t, bytes.HasPrefix(cpu.Bytes(), []byte{0x1f, 0x8b}), "a pprof file (gzip)")

	err = diag.FetchProfile(context.Background(), sock, "threads", 0, &bytes.Buffer{})
	require.Error(t, err)
	assert.Contains(t, err.Error(), "cpu, heap or goroutines")

	cancel()
	<-served
	_, err = os.Stat(sock)
	assert.True(t, os.IsNotExist(err), "the socket goes with the relay")
}

// A socket left by a relay that was killed doesn't stop the next one from serving.
// Validates: FR-219
func TestAStaleSocketIsReplaced(t *testing.T) {
	sock := filepath.Join(shortDir(t), "diag", "profile.sock")
	require.NoError(t, os.MkdirAll(filepath.Dir(sock), 0o700))
	require.NoError(t, os.WriteFile(sock, nil, 0o600))
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go diag.ServeProfiles(ctx, sock, slog.New(slog.DiscardHandler))
	require.Eventually(t, func() bool {
		return diag.FetchProfile(context.Background(), sock, "goroutines", 0, &bytes.Buffer{}) == nil
	}, 5*time.Second, 20*time.Millisecond)
}

// Without a running relay, the command says what's wrong instead of hanging.
// Validates: FR-219
func TestNoRunningRelayIsSaid(t *testing.T) {
	err := diag.FetchProfile(context.Background(), filepath.Join(shortDir(t), "profile.sock"), "heap", 0, &bytes.Buffer{})
	require.Error(t, err)
	assert.Contains(t, err.Error(), "is the relay running")
}
