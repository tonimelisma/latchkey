package agent

import (
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// Validates: FR-065b
func TestHealthIsRead(t *testing.T) {
	proc := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(proc, "meminfo"), []byte("MemTotal:        8000000 kB\nMemFree:          100000 kB\nMemAvailable:    3000000 kB\n"), 0o600))
	require.NoError(t, os.WriteFile(filepath.Join(proc, "loadavg"), []byte("0.42 0.30 0.20 1/200 4242\n"), 0o600))
	h := readHealth(proc, []string{"/", "/", filepath.Join(proc, "nowhere")})
	require.NotNil(t, h)
	assert.Equal(t, int64(3000000<<10), h.MemoryFreeBytes)
	assert.Equal(t, int64(8000000<<10), h.MemoryTotalBytes)
	require.NotNil(t, h.Load)
	assert.InDelta(t, 0.42, *h.Load, 0.001)
	assert.Positive(t, h.CPUs)
	require.Len(t, h.Disks, 1, "a file system is told once")
	assert.Equal(t, "/", h.Disks[0].Path)
	assert.Positive(t, h.Disks[0].TotalBytes)
	assert.LessOrEqual(t, h.Disks[0].FreeBytes, h.Disks[0].TotalBytes)

	assert.Nil(t, readHealth(filepath.Join(proc, "nowhere"), nil), "nothing known, nothing told")
}

// Validates: FR-065b
func TestADiskThatNeverAnswersHoldsNothingUp(t *testing.T) {
	stuck := make(chan struct{})
	reads := 0
	h := &healthReader{read: func() *agentproto.Health {
		reads++
		if reads > 1 {
			<-stuck
		}
		return &agentproto.Health{CPUs: reads}
	}}
	require.Equal(t, 1, h.now().CPUs)
	began := time.Now()
	assert.Equal(t, 1, h.now().CPUs, "the last reading")
	assert.Equal(t, 1, h.now().CPUs, "and no second reading beside the stuck one")
	assert.Less(t, time.Since(began), 5*time.Second)
	close(stuck)
	assert.Eventually(t, func() bool { return h.now().CPUs >= 2 }, 5*time.Second, 10*time.Millisecond)
}
