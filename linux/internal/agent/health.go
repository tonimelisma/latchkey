package agent

import (
	"os"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// healthWithin is how long a state waits for the health reading.
const healthWithin = time.Second

// healthReader reads the server's room and load for the state (FR-065b). Asking a network file
// system that is gone for its room can block for ever, so a reading runs on its own: a state waits
// for it a second and otherwise goes with the last one, and no second reading starts beside it.
type healthReader struct {
	read func() *agentproto.Health

	mu      sync.Mutex
	last    *agentproto.Health
	reading chan struct{} // closed when the running reading is over
}

var serverHealth = &healthReader{read: func() *agentproto.Health { return readHealth("/proc", []string{"/", "/home", "/var"}) }}

func (h *healthReader) now() *agentproto.Health {
	h.mu.Lock()
	running := h.reading
	if running == nil {
		running = make(chan struct{})
		h.reading = running
		go func() {
			v := h.read()
			h.mu.Lock()
			h.last, h.reading = v, nil
			h.mu.Unlock()
			close(running)
		}()
	}
	h.mu.Unlock()
	select {
	case <-running:
	case <-time.After(healthWithin):
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.last
}

// readHealth reads the room of the file systems at paths, each file system once, and the memory
// and load the kernel gives in proc. Nil when there is nothing.
func readHealth(proc string, paths []string) *agentproto.Health {
	h := &agentproto.Health{Disks: disks(paths)}
	h.MemoryFreeBytes, h.MemoryTotalBytes = memory(proc + "/meminfo")
	if data, err := os.ReadFile(proc + "/loadavg"); err == nil { //nolint:gosec // the kernel's file; a test's stand-in
		first, _, _ := strings.Cut(string(data), " ")
		if load, err := strconv.ParseFloat(first, 64); err == nil {
			h.Load, h.CPUs = &load, runtime.NumCPU()
		}
	}
	if len(h.Disks) == 0 && h.MemoryTotalBytes == 0 && h.Load == nil {
		return nil
	}
	return h
}

// memory is the kernel's estimate of what programs can still get without swapping, and all of it.
func memory(path string) (free, total int64) {
	data, err := os.ReadFile(path) //nolint:gosec // the kernel's file; a test's stand-in
	if err != nil {
		return 0, 0
	}
	for line := range strings.Lines(string(data)) {
		name, rest, _ := strings.Cut(line, ":")
		fields := strings.Fields(rest)
		if len(fields) == 0 {
			continue
		}
		kb, err := strconv.ParseInt(fields[0], 10, 64)
		if err != nil {
			continue
		}
		switch name {
		case "MemAvailable":
			free = kb << 10
		case "MemTotal":
			total = kb << 10
		}
	}
	return free, total
}
