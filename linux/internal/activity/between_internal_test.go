package activity

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// A busy server's file of a day held 600 MB, and reading it all for a report took longer than the relay waits, so the
// report went without the server's part.
// Validates: FR-1444
func TestBetweenReadsOnlyTheTimeAskedFor(t *testing.T) {
	f := Files{Dir: t.TempDir(), Old: filepath.Join(t.TempDir(), "none")}
	day := time.Date(2026, 12, 11, 0, 0, 0, 0, time.UTC)
	big := json.RawMessage(`["` + strings.Repeat("x", 20_000) + `"]`)
	var file []byte
	for i := range 1400 { // a line a minute; every seventh is a call that began three minutes before it was written
		at := day.Add(time.Duration(i) * time.Minute)
		if i%7 == 0 && i > 3 {
			at = at.Add(-3 * time.Minute)
		}
		b, err := encode(Entry{Kind: "call", CallID: fmt.Sprint(i), Tool: "t", At: at, Arguments: json.RawMessage(`{}`), Result: big})
		require.NoError(t, err)
		file = append(file, b...)
		if i%100 == 50 {
			file = append(file, "{\"v\":1,\"at\":\"half a li\n"...)
		}
	}
	path := f.dayPath("2026-12-11")
	require.NoError(t, os.WriteFile(path, file, 0o600))

	all := func(_, _ string) bool { return true }
	for _, span := range [][2]time.Duration{{0, time.Minute}, {10 * time.Hour, 11 * time.Hour}, {23 * time.Hour, 24 * time.Hour}, {-time.Hour, 25 * time.Hour}} {
		from, to := day.Add(span[0]), day.Add(span[1])
		var want []string
		require.NoError(t, scan(path, func(b []byte, _ int64) {
			if e, ok := decode(b); ok && !e.At.Before(from) && !e.At.After(to) {
				want = append(want, e.CallID)
			}
		}))
		found, err := f.Between(from, to, all)
		require.NoError(t, err)
		var got []string
		for _, e := range found {
			got = append(got, e.CallID)
		}
		assert.ElementsMatch(t, want, got, "%v", span)
		assert.NotEmpty(t, got)
	}

	start, err := seek(path, day.Add(22*time.Hour))
	require.NoError(t, err)
	assert.Greater(t, start, int64(len(file))*8/10, "begins near the time")

	one, err := f.Between(day, day.Add(24*time.Hour), func(kind, id string) bool { return kind == "call" && id == "700" })
	require.NoError(t, err)
	assert.Len(t, one, 1)
}
