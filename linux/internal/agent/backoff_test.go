package agent

import (
	"testing"
	"time"
)

// Validates: FR-004a
func TestBackoffDoublesFromOneSecondToTen(t *testing.T) {
	d := time.Second
	for _, want := range []time.Duration{2, 4, 8, 10, 10} {
		if d = nextBackoff(d); d != want*time.Second {
			t.Fatalf("got %s, want %s", d, want*time.Second)
		}
	}
}
