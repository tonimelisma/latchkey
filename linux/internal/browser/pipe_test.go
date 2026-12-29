package browser

import (
	"bytes"
	"io"
	"log/slog"
	"runtime"
	"strings"
	"testing"
	"testing/iotest"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

// Validates: FR-1750
func TestAnEnormousResultIsNotTakenIn(t *testing.T) {
	b := start(t, t.TempDir()) // alone: it measures what the whole program allocates
	s := site(t, map[string]string{"/": `<title>Log</title><script>var runs = 0</script>`})
	ok(t, run(t, b, "browser_look", tools.Args{"url": s.URL}))
	for _, code := range []string{"runs++; 'x'.repeat(100e6)", "runs++; ({all: 'x'.repeat(100e6)})", "runs++; throw 'x'.repeat(100e6)"} {
		var before, after runtime.MemStats
		runtime.ReadMemStats(&before)
		said := ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "code": code}))
		runtime.ReadMemStats(&after)
		assert.Contains(t, said, "too long to be read", code)
		assert.Less(t, (after.TotalAlloc-before.TotalAlloc)>>20, uint64(400), "MB for a result of 100 MB: %s", code)
	}
	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "script", "code": "runs"})), "\n3\n", "each ran once, and the page can be used")
}

func TestOnlyTooLongMessagesAreReplaced(t *testing.T) {
	t.Parallel()
	x := strings.Repeat("x", 200_000)
	exact := `{"id":3,"result":"` + strings.Repeat("y", 100_000-20-1) + `"}`
	require.Len(t, exact+"\x00", 100_000)
	in := strings.Join([]string{
		`{"id":1,"result":{}}`,
		`{"id":2,"result":{"value":",\"sessionId\":\"FAKE\"}` + x + `"},"sessionId":"AB12"}`,
		exact,
		`{"method":"Page.event","params":{"id":9,"text":"` + x + `"},"sessionId":"AB12"}`,
		`{"id":4,"result":{"value":"` + x + `"}}`,
		`{"id":5,"result":{}}`, "",
	}, "\x00")
	want := strings.Join([]string{
		`{"id":1,"result":{}}`,
		`{"error":{"code":-1,"message":"the answer is too long"},"id":2,"sessionId":"AB12"}`,
		exact,
		`{"error":{"code":-1,"message":"the answer is too long"},"id":4}`,
		`{"id":5,"result":{}}`, "",
	}, "\x00")
	for name, from := range map[string]io.Reader{
		"at once": strings.NewReader(in), "in halves": iotest.HalfReader(strings.NewReader(in)), "byte by byte": iotest.OneByteReader(strings.NewReader(in)),
	} {
		var out bytes.Buffer
		require.NoError(t, passOn(&out, from, 100_000, slog.New(slog.DiscardHandler)), name)
		assert.Equal(t, want, out.String(), name)
	}
}
