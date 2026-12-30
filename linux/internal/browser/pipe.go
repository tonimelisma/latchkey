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
	"strconv"
	"sync"
	"syscall"
	"time"

	"github.com/chromedp/cdproto"
	cdpbrowser "github.com/chromedp/cdproto/browser"
	"github.com/chromedp/cdproto/target"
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

// link is Latchkey's place between Chromium and chromedp. chromedp has no limit of its own on a message's length, and
// its pipes can't be given to another program.
type link struct {
	to, from *os.File      // Chromium's pipes: what it reads, and what it writes
	in       *bufio.Reader // of from
	log      *slog.Logger

	sending sync.Mutex // one message at a time to Chromium; handOver keeps it

	mu     sync.Mutex
	mine   map[int]bool  // the commands of handOver that have no answer yet; nil: chromedp gets what comes
	passed chan struct{} // closed once nobody reads from any more
}

// errHandedOver ends the reading of Chromium's messages for the next version of the program.
var errHandedOver = errors.New("the next version reads on")

// linked has Chromium's messages go through a link of its own, which made gets.
func linked(log *slog.Logger, made func(*link)) func(*exec.Cmd) {
	return func(cmd *exec.Cmd) {
		l, err := between(cmd, log)
		if err != nil {
			log.Warn("Chromium's messages have no limit, and it can't outlast an update", "err", err)
		}
		made(l)
	}
}

// between has Chromium use pipes of Latchkey's own. ExtraFiles holds the ends chromedp made for it: what it reads from,
// then what it writes to. They become the new pipes' ends under the same numbers, since chromedp closes those once
// Chromium runs.
func between(cmd *exec.Cmd, log *slog.Logger) (*link, error) {
	if len(cmd.ExtraFiles) != 2 {
		return nil, fmt.Errorf("chromedp gave %d pipes, not 2", len(cmd.ExtraFiles))
	}
	theirR, theirW := int(cmd.ExtraFiles[0].Fd()), int(cmd.ExtraFiles[1].Fd())
	itsR, to, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	defer func() { _ = itsR.Close() }()
	from, itsW, err := os.Pipe()
	if err != nil {
		_ = to.Close()
		return nil, err
	}
	defer func() { _ = itsW.Close() }()
	syscall.ForkLock.RLock() // no program started meanwhile gets a copy
	defer syscall.ForkLock.RUnlock()
	commands, err1 := swap(theirR, itsR, "from chromedp")
	answers, err2 := swap(theirW, itsW, "to chromedp")
	if err := errors.Join(err1, err2); err != nil {
		for _, f := range []*os.File{to, from, commands, answers} {
			if f != nil {
				_ = f.Close()
			}
		}
		return nil, err
	}
	l := &link{to: to, from: from, in: bufio.NewReaderSize(from, 64<<10), log: log}
	l.start(commands, answers)
	return l, nil
}

// swap puts ours under the number of theirs, and gives what was there.
func swap(theirs int, ours *os.File, name string) (*os.File, error) {
	kept, err := unix.Dup(theirs)
	if err != nil {
		return nil, err
	}
	unix.CloseOnExec(kept)
	was := os.NewFile(uintptr(kept), name)
	if err := unix.Dup2(int(ours.Fd()), theirs); err != nil {
		_ = was.Close()
		return nil, err
	}
	unix.CloseOnExec(theirs)
	return was, nil
}

// start passes messages on until either end is gone. Either end's end is the other's: Chromium ends once nobody writes to
// it, and chromedp once Chromium has ended.
func (l *link) start(commands, answers *os.File) {
	l.passed = make(chan struct{})
	go func() {
		defer func() { _ = commands.Close() }()
		in := bufio.NewReaderSize(commands, 64<<10)
		for {
			msg, err := in.ReadBytes(0)
			if err == nil {
				err = l.send(msg)
			}
			if err != nil {
				_ = l.to.Close()
				return
			}
		}
	}()
	go func() {
		err := passOn(answersTo{l, answers}, l.in, maxMessage, l.log)
		if errors.Is(err, errHandedOver) { // the pipes stay open for the next version
			close(l.passed)
			return
		}
		if err != nil {
			l.log.Debug("Chromium's messages ended", "err", err)
		}
		_, _ = l.from.Close(), answers.Close()
		close(l.passed)
	}()
}

func (l *link) send(msg []byte) error {
	l.sending.Lock()
	defer l.sending.Unlock()
	_, err := l.to.Write(msg)
	return err
}

// answersTo gives chromedp each message, or takes it while the browser is handed over.
type answersTo struct {
	l  *link
	to io.Writer
}

func (a answersTo) Write(msg []byte) (int, error) {
	a.l.mu.Lock()
	mine := a.l.mine
	if mine == nil {
		a.l.mu.Unlock()
		return a.to.Write(msg)
	}
	defer a.l.mu.Unlock()
	if id := answerID.FindSubmatch(msg); id != nil {
		n, _ := strconv.Atoi(string(id[1]))
		delete(mine, n)
	}
	if len(mine) == 0 {
		return 0, errHandedOver
	}
	return len(msg), nil
}

// firstOfMine is above every number that chromedp gives a command.
const firstOfMine = 1 << 30

// handOver ends chromedp's connections to the tabs, stops all messages, and gives what of the next message has been read
// already. chromedp gets nothing from then on, and can send nothing.
func (l *link) handOver(sessions []target.SessionID, most time.Duration) (rest []byte, err error) {
	l.sending.Lock() // and never let go
	var commands []byte
	mine := map[int]bool{}
	add := func(method string, params any) error {
		id := firstOfMine + len(mine)
		mine[id] = true
		msg, err := json.Marshal(map[string]any{"id": id, "method": method, "params": params})
		commands = append(append(commands, msg...), 0)
		return err
	}
	for _, s := range sessions {
		err = errors.Join(err, add(target.CommandDetachFromTarget, target.DetachFromTargetParams{SessionID: s}))
	}
	if err = errors.Join(err, add(cdpbrowser.CommandGetVersion, struct{}{})); err != nil { // its answer is the last
		return nil, err
	}
	l.mu.Lock()
	l.mine = mine
	l.mu.Unlock()
	if _, err := l.to.Write(commands); err != nil {
		return nil, err
	}
	select {
	case <-l.passed:
	case <-time.After(most):
		return nil, errors.New("Chromium didn't answer in time") //nolint:staticcheck // a name
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	if len(l.mine) > 0 {
		return nil, errors.New("Chromium ended") //nolint:staticcheck // a name
	}
	rest, err = l.in.Peek(l.in.Buffered())
	return bytes.Clone(rest), err
}

// close ends the connection, and Chromium with it.
func (l *link) close() { _, _ = l.to.Close(), l.from.Close() }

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
