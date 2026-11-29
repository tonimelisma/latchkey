// Package diag lets the person running a relay see what the running relay uses: a line in its
// log every hour (FR-218), and profiles taken on demand through a socket only the relay's own
// user can open (FR-219). Both exist because a relay once kept a core busy for hours while its
// log showed nothing, and finding why took a profiler on the host and a rebuild of the binary
// (2026-11-29).
package diag

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"runtime/metrics"
	"runtime/pprof"
	"strconv"
	"syscall"
	"time"
)

// StatsEvery is how often the running relay logs its stats line (FR-218).
const StatsEvery = time.Hour

// LogStats logs one "relay stats" line every interval until ctx ends: the CPU time the process
// used in that interval (and as a share of one core), its CPU time in all, its goroutines, the
// heap's live objects and everything Go has mapped, and machines() connected machines.
func LogStats(ctx context.Context, logger *slog.Logger, every time.Duration, machines func() int) {
	t := time.NewTicker(every)
	defer t.Stop()
	lastCPU, lastAt := cpuTime(), time.Now()
	samples := []metrics.Sample{
		{Name: "/memory/classes/heap/objects:bytes"},
		{Name: "/memory/classes/total:bytes"},
	}
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
		cpu, at := cpuTime(), time.Now()
		used, wall := cpu-lastCPU, at.Sub(lastAt)
		// The difference of the whole milliseconds used so far, not the interval's own rounded
		// down: the lines then add up to the CPU used, short of at most one millisecond in all
		// (rounding each line down lost up to one per line; a test summing them saw 147 of 150).
		ms := cpu.Milliseconds() - lastCPU.Milliseconds()
		lastCPU, lastAt = cpu, at
		metrics.Read(samples)
		logger.Info("relay stats",
			"cpu_ms", ms,
			"cpu_pct", int64(100*used/max(wall, time.Nanosecond)),
			"cpu_total_s", int64(cpu.Seconds()),
			"goroutines", runtime.NumGoroutine(),
			"heap_bytes", samples[0].Value.Uint64(),
			"go_bytes", samples[1].Value.Uint64(),
			"machines", machines(),
		)
	}
}

// cpuTime is the user and system CPU time this process has used.
func cpuTime() time.Duration {
	var ru syscall.Rusage
	if err := syscall.Getrusage(syscall.RUSAGE_SELF, &ru); err != nil {
		return 0
	}
	return time.Duration(ru.Utime.Nano() + ru.Stime.Nano())
}

// Profile kinds the socket serves.
const (
	ProfileCPU        = "cpu"        // pprof's CPU profile over the seconds asked
	ProfileHeap       = "heap"       // pprof's heap profile
	ProfileGoroutines = "goroutines" // every goroutine's stack, as text
)

// DefaultCPUSeconds and MaxCPUSeconds bound a CPU profile's length.
const (
	DefaultCPUSeconds = 30
	MaxCPUSeconds     = 300
)

const kinds = "cpu, heap or goroutines"

// ServeProfiles serves profiles of this process on a Unix socket at path until ctx ends, then
// removes it. The socket's folder is made the relay user's alone (0700) before the socket exists,
// so no other user of the server can connect even for a moment; the folder is never the data
// folder itself. Profiles go only to this socket, never to the relay's public port. When the
// socket can't be made, the relay runs without it and logs why.
func ServeProfiles(ctx context.Context, path string, logger *slog.Logger) {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		logger.Warn("no profile socket", "socket", path, "err", err)
		return
	}
	if err := os.Chmod(dir, 0o700); err != nil { //nolint:gosec // a folder: 0700 is the owner's alone, and x lets the owner reach the socket

		logger.Warn("no profile socket", "socket", path, "err", err)
		return
	}
	// A socket left by a relay that was killed would refuse the new one.
	if err := os.Remove(path); err != nil && !errors.Is(err, fs.ErrNotExist) {
		logger.Warn("no profile socket", "socket", path, "err", err)
		return
	}
	l, err := (&net.ListenConfig{}).Listen(ctx, "unix", path)
	if err != nil {
		logger.Warn("no profile socket", "socket", path, "err", err)
		return
	}
	_ = os.Chmod(path, 0o600)
	mux := http.NewServeMux()
	mux.HandleFunc("/"+ProfileCPU, serveCPU)
	mux.HandleFunc("/"+ProfileHeap, func(w http.ResponseWriter, _ *http.Request) {
		_ = pprof.Lookup("heap").WriteTo(w, 0)
	})
	mux.HandleFunc("/"+ProfileGoroutines, func(w http.ResponseWriter, _ *http.Request) {
		_ = pprof.Lookup("goroutine").WriteTo(w, 2)
	})
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "no profile "+r.URL.Path[1:]+": "+kinds, http.StatusNotFound)
	})
	srv := &http.Server{Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	go func() {
		<-ctx.Done()
		_ = srv.Close()
	}()
	_ = srv.Serve(l)
	_ = os.Remove(path)
}

func serveCPU(w http.ResponseWriter, r *http.Request) {
	seconds, err := strconv.Atoi(r.URL.Query().Get("seconds"))
	if err != nil || seconds < 1 || seconds > MaxCPUSeconds {
		http.Error(w, fmt.Sprintf("seconds must be 1 to %d", MaxCPUSeconds), http.StatusBadRequest)
		return
	}
	if err := pprof.StartCPUProfile(w); err != nil { // one at a time: the runtime has one profiler
		http.Error(w, "a CPU profile is already being taken: "+err.Error(), http.StatusConflict)
		return
	}
	t := time.NewTimer(time.Duration(seconds) * time.Second)
	defer t.Stop()
	select {
	case <-t.C:
	case <-r.Context().Done():
	}
	pprof.StopCPUProfile()
}

// FetchProfile asks the running relay's socket at path for a profile of kind and copies it to
// out; seconds is a CPU profile's length (0: DefaultCPUSeconds).
func FetchProfile(ctx context.Context, path, kind string, seconds time.Duration, out io.Writer) error {
	target := "http://relay/" + kind
	limit := 30 * time.Second
	switch kind {
	case ProfileCPU:
		if seconds == 0 {
			seconds = DefaultCPUSeconds * time.Second
		}
		target += "?seconds=" + strconv.Itoa(int(seconds.Seconds()))
		limit += seconds
	case ProfileHeap, ProfileGoroutines:
	default:
		return fmt.Errorf("%q is not a profile: %s", kind, kinds)
	}
	ctx, cancel := context.WithTimeout(ctx, limit) // never waits on the relay without a deadline
	defer cancel()
	client := &http.Client{Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", path)
		},
	}}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if err != nil {
		return err
	}
	resp, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("can't reach the relay's profile socket %s (is the relay running, as the same user?): %w", path, err)
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode != http.StatusOK {
		msg, _ := io.ReadAll(io.LimitReader(resp.Body, 1024))
		return fmt.Errorf("the relay refused: %s", bytesTrim(msg))
	}
	_, err = io.Copy(out, resp.Body)
	return err
}

func bytesTrim(b []byte) string {
	for len(b) > 0 && (b[len(b)-1] == '\n' || b[len(b)-1] == ' ') {
		b = b[:len(b)-1]
	}
	return string(b)
}
