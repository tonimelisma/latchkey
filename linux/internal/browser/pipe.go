package browser

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"os/exec"
	"regexp"
	"syscall"

	"github.com/chromedp/cdproto"
	"golang.org/x/sys/unix"
)

const (
	// maxMessage is the longest message taken from Chromium. It sends a script's text whole, however long, and
	// reading one takes about ten times its length in memory.
	maxMessage = 32 << 20
	// tooLongCode marks the error put in place of a longer answer. Chromium's own are JSON-RPC's.
	tooLongCode = -1
)

// tooLong reports whether Chromium's answer was longer than maxMessage. What was asked for has been done.
func tooLong(err error) bool {
	var e *cdproto.Error
	return errors.As(err, &e) && e.Code == tooLongCode
}

// limitMessages puts Latchkey between Chromium and chromedp, which has no limit of its own.
func limitMessages(log *slog.Logger) func(*exec.Cmd) {
	return func(cmd *exec.Cmd) {
		endWithLatchkey(cmd)
		if err := between(cmd, log); err != nil {
			log.Warn("Chromium's messages have no limit", "err", err)
		}
	}
}

// between has Chromium write to a pipe of Latchkey's own. ExtraFiles holds the ends chromedp made for it: what it
// reads from, then what it writes to. The second becomes the new pipe's end under the same number, since chromedp
// closes that one once Chromium runs.
func between(cmd *exec.Cmd, log *slog.Logger) error {
	if len(cmd.ExtraFiles) != 2 {
		return fmt.Errorf("chromedp gave %d pipes, not 2", len(cmd.ExtraFiles))
	}
	theirs := int(cmd.ExtraFiles[1].Fd())
	r, w, err := os.Pipe()
	if err != nil {
		return err
	}
	defer func() { _ = w.Close() }()
	syscall.ForkLock.RLock() // no program started meanwhile gets a copy
	defer syscall.ForkLock.RUnlock()
	kept, err := unix.Dup(theirs)
	if err != nil {
		_ = r.Close()
		return err
	}
	unix.CloseOnExec(kept)
	out := os.NewFile(uintptr(kept), "to chromedp")
	if err := unix.Dup2(int(w.Fd()), theirs); err != nil {
		_, _ = r.Close(), out.Close()
		return err
	}
	unix.CloseOnExec(theirs)
	go func() {
		// Either end's end is the other's: Chromium ends once nobody reads, and chromedp once nobody writes.
		defer func() { _, _ = r.Close(), out.Close() }()
		if err := passOn(out, r, maxMessage, log); err != nil {
			log.Debug("Chromium's messages ended", "err", err)
		}
	}()
	return nil
}

// answerID and answerSession are the ends of an answer, which Chromium writes: what a page gives stands between.
var (
	answerID      = regexp.MustCompile(`^\{"id":(\d+),`)
	answerSession = regexp.MustCompile(`,"sessionId":"([0-9A-Za-z]+)"\}$`)
)

// passOn copies messages, each ended by a zero byte, and never holds more than limit of one. In place of a longer
// answer goes an error, so that whoever asked isn't left waiting; a longer event is left out.
func passOn(to io.Writer, from io.Reader, limit int, log *slog.Logger) error {
	in := bufio.NewReaderSize(from, 64<<10)
	var msg []byte // of one that is too long, only its start and its end
	size := 0
	for {
		part, err := in.ReadSlice(0)
		if err != nil && !errors.Is(err, bufio.ErrBufferFull) {
			if errors.Is(err, io.EOF) {
				return nil
			}
			return err
		}
		size += len(part)
		if msg = append(msg, part...); size > limit {
			msg = ends(msg)
		}
		if err != nil {
			continue // the message goes on
		}
		if size > limit {
			msg = inPlaceOf(bytes.TrimSuffix(msg, []byte{0}))
			log.Warn("a message of Chromium's was too long", "bytes", size, "answer", msg != nil)
		}
		if len(msg) > 0 {
			if _, err := to.Write(msg); err != nil {
				return err
			}
		}
		if msg, size = msg[:0], 0; cap(msg) > 1<<20 {
			msg = nil
		}
	}
}

// ends are the first and the last bytes of a message, enough for its ID and its session.
func ends(msg []byte) []byte {
	const each = 256
	if len(msg) <= 2*each {
		return msg
	}
	if cap(msg) <= 1<<20 { // in place: this comes for every part of a long message
		return append(msg[:each], msg[len(msg)-each:]...)
	}
	return append(bytes.Clone(msg[:each]), msg[len(msg)-each:]...)
}

// inPlaceOf is the error that stands for a message with these ends, nil for an event.
func inPlaceOf(msg []byte) []byte {
	id := answerID.FindSubmatch(msg)
	if id == nil {
		return nil
	}
	m := map[string]any{"id": json.RawMessage(id[1]), "error": map[string]any{"code": tooLongCode, "message": "the answer is too long"}}
	if s := answerSession.FindSubmatch(msg); s != nil {
		m["sessionId"] = string(s[1])
	}
	b, err := json.Marshal(m)
	if err != nil {
		return nil
	}
	return append(b, 0)
}
