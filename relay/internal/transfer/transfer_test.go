package transfer

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/stretchr/testify/assert"
)

// Validates: FR-233
func TestSpan(t *testing.T) {
	const tag = `"v1"`
	for _, c := range []struct {
		name, header, ifRange string
		from, length          int64
		status                int
	}{
		{"none", "", "", 0, 100, 200},
		{"a part", "bytes=10-19", "", 10, 10, 206},
		{"to the end", "bytes=90-", "", 90, 10, 206},
		{"past the end", "bytes=90-500", "", 90, 10, 206},
		{"the last ten", "bytes=-10", "", 90, 10, 206},
		{"more than there is", "bytes=-500", "", 0, 100, 206},
		{"after the end", "bytes=100-", "", 0, 0, 416},
		{"huge", "bytes=99999999999999999999-", "", 0, 0, 416},
		{"the last none", "bytes=-0", "", 0, 0, 416},
		{"several", "bytes=0-1,5-6", "", 0, 100, 200},
		{"backwards", "bytes=9-3", "", 0, 100, 200},
		{"a sign", "bytes=+1-5", "", 0, 100, 200},
		{"another unit", "lines=1-5", "", 0, 100, 200},
		{"this state", "bytes=1-5", tag, 1, 5, 206},
		{"another state", "bytes=1-5", `"v2"`, 0, 100, 200},
	} {
		t.Run(c.name, func(t *testing.T) {
			r := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/files/x", nil)
			r.Header.Set("Range", c.header)
			r.Header.Set("If-Range", c.ifRange)
			from, length, status := span(r, 100, tag)
			assert.Equal(t, []int64{c.from, c.length, int64(c.status)}, []int64{from, length, int64(status)})
		})
	}
}
