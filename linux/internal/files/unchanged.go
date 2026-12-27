package files

import (
	"errors"
	"io"
	"os"
	"sync/atomic"
)

var errChanged = errors.New("the file changed while it was being sent")

// unchanged reads part of a file and gives the last bytes only if the file is still the one that
// was described: what the app has fetched is then all of one state, or visibly cut short.
type unchanged struct {
	file    *os.File
	version string
	at      int64
	left    int64
	changed atomic.Bool // the request's own goroutine reads
}

func (u *unchanged) Read(b []byte) (int, error) {
	if u.left == 0 {
		return 0, io.EOF
	}
	if int64(len(b)) > u.left {
		b = b[:u.left]
	}
	n, err := u.file.ReadAt(b, u.at)
	if errors.Is(err, io.EOF) && n < len(b) { // shorter than it was
		u.changed.Store(true)
		return 0, errChanged
	}
	if err != nil && !errors.Is(err, io.EOF) {
		return 0, err
	}
	if int64(n) == u.left {
		if v, err := versionOf(u.file); err != nil || v != u.version {
			u.changed.Store(true)
			return 0, errChanged
		}
	}
	u.at, u.left = u.at+int64(n), u.left-int64(n)
	return n, nil
}
