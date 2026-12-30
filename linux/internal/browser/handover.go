package browser

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"slices"
	"sync"
	"syscall"
	"time"

	cdpbrowser "github.com/chromedp/cdproto/browser"
	"github.com/chromedp/cdproto/target"
	"github.com/chromedp/chromedp"
)

// Chromium and its pages go on while a new version of the program takes over (ADR 0289): it gets Chromium's pipes, and
// makes connections of its own to the tabs. A script's result comes over the connection that began it, so an update waits
// for scripts.

// browserState is a running Chromium as the next version of the program gets it.
type browserState struct {
	PID      int           `json:"pid"`
	To       int           `json:"to"`   // the open file of the pipe it reads
	From     int           `json:"from"` // and of the one it writes
	Rest     []byte        `json:"rest"` // what was read of it and belongs to the next message
	Program  string        `json:"program"`
	Modified time.Time     `json:"modified"`
	Size     int64         `json:"size"`
	First    target.ID     `json:"first"`
	Pages    []pageState   `json:"pages"`
	Hidden   []hiddenState `json:"hidden"`
}

type pageState struct {
	ID      target.ID      `json:"id"`
	Opener  target.ID      `json:"opener"`
	Name    string         `json:"name"`
	Used    time.Time      `json:"used"`
	Title   string         `json:"title"`
	URL     string         `json:"url"`
	Told    []string       `json:"told"`
	Latest  string         `json:"latest"`
	Numbers map[string]int `json:"numbers"`
	Runs    []runState     `json:"runs"`
	Record  []event        `json:"record"`
}

// runState is a script that ended and whose result Claude may not have had.
type runState struct {
	Code  string    `json:"code"`
	Began time.Time `json:"began"`
	Ended time.Time `json:"ended"`
	Said  string    `json:"said"`
	Err   string    `json:"err"`
	Told  bool      `json:"told"`
}

type hiddenState struct {
	Value string    `json:"value"`
	Until time.Time `json:"until"`
}

// Unsettled is whether something goes on in the pages that can't be handed over: a script, a question, a file on its way.
func (b *Browser) Unsettled() bool {
	if b.Busy() {
		return true
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.root == nil || b.root.Err() != nil {
		return false
	}
	for _, s := range b.saves {
		if !s.done() {
			return true
		}
	}
	for _, p := range b.pages {
		if p.ctx.Err() == nil && p.waiting() != nil {
			return true
		}
	}
	return len(b.windows) > 0
}

// Open is how many pages are open.
func (b *Browser) Open() int {
	b.mu.Lock()
	defer b.mu.Unlock()
	return len(b.pages)
}

// HandOver leaves Chromium to the next version of the program, and gives what that needs: its state, and the open files it
// must get. This browser can only be closed afterwards. Without a running Chromium there is nothing to give.
func (b *Browser) HandOver() (state json.RawMessage, files []int, err error) {
	b.starting.Lock()
	defer b.starting.Unlock()
	b.mu.Lock()
	root, l := b.root, b.link
	pages := make([]*webPage, 0, len(b.pages))
	for _, p := range b.pages {
		if p.ctx.Err() == nil {
			pages = append(pages, p)
		}
	}
	var sessions []target.SessionID
	if root != nil && root.Err() == nil && b.line != "" {
		sessions = append(sessions, b.line)
	}
	b.mu.Unlock()
	if root == nil || root.Err() != nil {
		return nil, nil, nil
	}
	if l == nil {
		return nil, nil, errors.New("Chromium's pipes aren't Latchkey's") //nolint:staticcheck // a name
	}
	b.keepSessions(root) // in case the next version can't take it
	var emptied sync.WaitGroup
	for _, p := range pages {
		emptied.Go(p.emptyLater)
	}
	emptied.Wait()

	s := browserState{PID: b.pid, Program: b.ran.path, Modified: b.ran.mod, Size: b.ran.size, First: b.first}
	contexts := []context.Context{root}
	for _, p := range pages {
		contexts = append(contexts, p.ctx)
		p.mu.Lock()
		for _, f := range p.frames {
			contexts = append(contexts, f)
		}
		s.Pages = append(s.Pages, p.state())
		p.mu.Unlock()
	}
	for _, c := range contexts {
		if t := chromedp.FromContext(c).Target; t != nil && c.Err() == nil {
			sessions = append(sessions, t.SessionID)
		}
	}
	s.Hidden = b.hidden.state()
	if s.Rest, err = l.handOver(sessions, 5*time.Second); err != nil {
		l.close()
		return nil, nil, err
	}
	b.mu.Lock()
	b.root, b.handed = nil, l
	b.mu.Unlock()
	for i, f := range []*os.File{l.to, l.from} {
		n, err := number(f)
		if err != nil {
			l.close()
			return nil, nil, err
		}
		files = append(files, n)
		*[]*int{&s.To, &s.From}[i] = n
	}
	state, err = json.Marshal(s)
	return state, files, err
}

// state is the page's, for the next version. The page's mu is held.
func (p *webPage) state() pageState {
	s := pageState{
		ID: p.id, Name: p.name, Used: p.used, Title: p.title, URL: p.url, Told: p.told, Latest: p.latest,
		Numbers: p.numbers, Record: p.record.all(),
	}
	if p.opener != nil {
		s.Opener = p.opener.id
	}
	for _, r := range p.runs {
		run := runState{Code: r.code, Began: r.began, Ended: time.Now(), Told: r.told, Err: "Latchkey was updated while the script ran. The script goes on in the page, but its result can't be had"}
		if !r.running() {
			run.Ended, run.Said, run.Err = r.ended, r.said, ""
			if r.err != nil {
				run.Err = r.err.Error()
			}
		}
		s.Runs = append(s.Runs, run)
	}
	return s
}

func (r *record) all() []event {
	r.mu.Lock()
	defer r.mu.Unlock()
	return slices.Clone(r.events)
}

func (h *hidden) state() (all []hiddenState) {
	h.live() // forgets those that are over
	h.mu.Lock()
	defer h.mu.Unlock()
	for v, s := range h.values {
		all = append(all, hiddenState{v, s.until})
	}
	return all
}

// number is the file's number. Fd would give it too, but have its reads block from then on.
func number(f *os.File) (n int, err error) {
	c, err := f.SyscallConn()
	if err != nil {
		return 0, err
	}
	err = c.Control(func(fd uintptr) { n = int(fd) })
	return n, err
}

// runs is the chromedp allocator for a Chromium that runs already.
type runs struct{ l *link }

// Attaches tells chromedp that it didn't start this browser.
func (runs) Attaches() bool { return true }

// Wait has nothing to wait for.
func (runs) Wait() {}

// Allocate connects to the browser.
func (r runs) Allocate(ctx context.Context, opts ...chromedp.BrowserOption) (*chromedp.Browser, error) {
	commands, toLink, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	fromLink, answers, err := os.Pipe()
	if err != nil {
		_, _ = commands.Close(), toLink.Close()
		return nil, err
	}
	r.l.start(commands, answers)
	return chromedp.NewBrowserTransport(ctx, chromedp.NewPipeConn(fromLink, toLink), opts...)
}

// Resume goes on with the Chromium that the version before this one handed over, and its pages. The error says what was
// lost; the browser works all the same.
func (b *Browser) Resume(state json.RawMessage) error {
	var s browserState
	if err := json.Unmarshal(state, &s); err != nil {
		return fmt.Errorf("the browser handed over can't be read: %w", err)
	}
	b.starting.Lock()
	defer b.starting.Unlock()
	start := time.Now()
	from := os.NewFile(uintptr(s.From), "from Chromium")
	l := &link{
		to: os.NewFile(uintptr(s.To), "to Chromium"), from: from, log: b.opts.Logger,
		in: bufio.NewReaderSize(io.MultiReader(bytes.NewReader(s.Rest), from), 64<<10),
	}
	exit := make(chan struct{})
	go func() {
		var status syscall.WaitStatus
		for {
			if _, err := syscall.Wait4(s.PID, &status, 0, nil); !errors.Is(err, syscall.EINTR) {
				close(exit)
				return
			}
		}
	}()
	for _, h := range s.Hidden {
		life := time.Duration(0)
		if !h.Until.IsZero() {
			life = max(time.Until(h.Until), time.Millisecond)
		}
		b.hidden.add(h.Value, life)
	}
	alloc, _ := chromedp.NewAllocatorContext(context.Background(), runs{l}) //nolint:govet // it ends with the browser's own context, in Close
	root, cancel := chromedp.NewContext(alloc, chromedp.WithTargetID(s.First))
	b.mu.Lock()
	b.saves, b.openers = map[string]*save{}, map[target.ID]target.ID{}
	b.windows, b.guards = map[target.ID]*webPage{}, map[target.SessionID]*webPage{}
	b.mu.Unlock()
	late := time.AfterFunc(20*time.Second, cancel)
	err := chromedp.Do(root)
	if err == nil {
		err = b.takeSaves(root)
	}
	if !late.Stop() || err != nil {
		cancel()
		l.close()
		_ = syscall.Kill(s.PID, syscall.SIGKILL)
		return fmt.Errorf("Chromium and its pages couldn't be taken over: %w", errors.Join(err, root.Err())) //nolint:staticcheck // a name
	}
	b.mu.Lock()
	b.root, b.link, b.pid, b.exit, b.first = root, l, s.PID, exit, s.First
	b.ran = build{s.Program, s.Modified, s.Size}
	b.mu.Unlock()
	if err := b.openLine(root); err != nil {
		b.opts.Logger.Warn("a window's first question may not be heard", "err", err)
	}
	err = b.takePages(root, s.Pages)
	b.opts.Logger.Info("Chromium taken over", "pages", len(s.Pages), "ms", time.Since(start).Milliseconds())
	go func() {
		<-exit
		b.opts.Logger.Info("Chromium stopped", "ran", time.Since(start).Round(time.Second))
	}()
	return err
}

// takePages connects to the pages at once, each on its own: one that is busy keeps none of the others.
func (b *Browser) takePages(root context.Context, states []pageState) error {
	ctx, cancel := context.WithTimeout(root, 10*time.Second)
	defer cancel()
	var all sync.WaitGroup
	lost := make([]error, len(states))
	for i, s := range states {
		all.Go(func() {
			p := b.newPage(root, s.ID, nil)
			p.name, p.used, p.title, p.url, p.told, p.latest = s.Name, s.Used, s.Title, s.URL, s.Told, s.Latest
			if s.Numbers != nil {
				p.numbers = s.Numbers
			}
			for _, e := range s.Record {
				p.record.add(e)
			}
			for _, r := range s.Runs {
				p.runs = append(p.runs, r.run(p))
			}
			if err := b.connect(ctx, p); err != nil {
				lost[i] = fmt.Errorf("page %s couldn't be taken over: %w", s.Name, err)
				p.cancel()
				return
			}
			b.noPasskeys(ctx, p)
			b.mu.Lock()
			b.pages[p.name] = p
			b.mu.Unlock()
		})
	}
	all.Wait()
	b.mu.Lock()
	defer b.mu.Unlock()
	for _, s := range states {
		p := b.pages[s.Name]
		for _, o := range b.pages {
			if p != nil && s.Opener != "" && o.id == s.Opener {
				p.opener = o
				o.mu.Lock()
				o.windows = append(o.windows, p)
				o.mu.Unlock()
			}
		}
	}
	return errors.Join(lost...)
}

func (s runState) run(p *webPage) *scriptRun {
	ctx, stop := context.WithCancelCause(p.ctx)
	r := &scriptRun{ctx: ctx, stop: stop, began: s.Began, code: s.Code, done: make(chan struct{}), told: s.Told}
	var err error
	if s.Err != "" {
		err = errors.New(s.Err)
	}
	r.over(s.Said, err)
	r.ended = s.Ended
	return r
}

// quit closes a Chromium that this program didn't start.
func (b *Browser) quit(l *link, pid int, exit <-chan struct{}) {
	err := l.send(fmt.Appendf(nil, `{"id":%d,"method":%q}`+"\x00", firstOfMine, cdpbrowser.CommandClose)) // chromedp sends it only for its own
	if err == nil {
		select {
		case <-exit:
			return
		case <-time.After(8 * time.Second):
			err = errors.New("it still runs")
		}
	}
	b.opts.Logger.Warn("Chromium didn't close cleanly", "err", err)
	select {
	case <-exit:
	default:
		_ = syscall.Kill(pid, syscall.SIGKILL)
	}
}
