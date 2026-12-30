package browser

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"
	"sync/atomic"
	"time"

	cdppage "github.com/chromedp/cdproto/page"
	"github.com/chromedp/chromedp"

	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

const (
	// checkMS is browser_check's deadline, as shell_check's: the longest wait and 15 s for the answer (ADR 0233).
	checkMS  = 195_000
	maxCheck = 180 // seconds
	// longestAlone is how long a running script keeps a page nobody asks about: one may never end.
	longestAlone = time.Hour
)

var (
	errHeld = errors.New("the script held the page up, so it was stopped. Part of what it does may have happened")
	errWent = errors.New("the script ended without a result: the page went to another address, was loaded again, or closed. Part of it may have happened")
)

// scriptRun is one script of Claude's, which can go on after the call that began it (FR-1765).
type scriptRun struct {
	ctx   context.Context // the page's, not that of a call
	began time.Time
	code  string                  // its first words, to tell it from another
	alive atomic.Bool             // it reached the page
	stop  context.CancelCauseFunc // gives up on its result
	done  chan struct{}
	ended time.Time // these three are set before done closes
	said  string
	err   error
	told  bool     // Claude had the result; the page's mu
	keep  *keeping // what it saves to, or nil; the page's mu
}

func (r *scriptRun) running() bool {
	select {
	case <-r.done:
		return false
	default:
		return true
	}
}

// begins notes a script. Results Claude had are forgotten then: until then an answer that got lost can be asked for again.
func (p *webPage) begins(code string) *scriptRun {
	ctx, stop := context.WithCancelCause(p.ctx)
	r := &scriptRun{ctx: ctx, stop: stop, began: time.Now(), code: oneLine(code, 60), done: make(chan struct{})}
	p.mu.Lock()
	defer p.mu.Unlock()
	p.runs = append(slices.DeleteFunc(p.runs, func(r *scriptRun) bool { return r.told }), r)
	return r
}

// over notes the script's end.
func (r *scriptRun) over(said string, err error) {
	r.said, r.err, r.ended = said, err, time.Now()
	close(r.done)
	r.stop(nil)
}

func (p *webPage) forget(r *scriptRun) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.runs = slices.DeleteFunc(p.runs, func(x *scriptRun) bool { return x == r })
	r.stop(nil)
}

func (p *webPage) scripts() []*scriptRun {
	p.mu.Lock()
	defer p.mu.Unlock()
	return slices.Clone(p.runs)
}

// working reports whether a script runs in the page and somebody asked about the page lately.
func (p *webPage) working() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return time.Since(p.used) < longestAlone && slices.ContainsFunc(p.runs, (*scriptRun).running)
}

// Busy is whether a restart would stop a script.
func (b *Browser) Busy() bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	for _, p := range b.pages {
		if p.ctx.Err() == nil && p.working() {
			return true
		}
	}
	return false
}

// ongoing is a script that goes on after its call, as a task (ADR 0280). A page that asks something ends the
// task: the script waits for that answer, and only Claude can give it.
func (p *webPage) ongoing(r *scriptRun) *tools.Ongoing {
	done := make(chan struct{})
	go func() {
		defer close(done)
		p.awaitOne(p.ctx, []*scriptRun{r}, longestTask)
	}()
	goes := &tools.Ongoing{
		About: "The script goes on in page " + p.name + ", which can be used meanwhile. Opening another address in the page, or closing it, ends the script.",
		Done:  done,
		Result: func() tools.Result {
			if r.running() {
				if asker, d := p.asking(); d != nil {
					return tools.Text(asks(asker, d) + " The script in page " + p.name + " goes on after that. Get its result with browser_check then.")
				}
				return tools.Text("The script still runs. Get its result with browser_check, page " + p.name + ".")
			}
			p.mu.Lock()
			defer p.mu.Unlock()
			said, failed := r.outcome("")
			answer := tools.Text(said)
			answer.IsError = failed
			return answer
		},
		Stop: p.reload,
		// A page whose script somebody waits for is in use.
		Asked: p.touch,
	}
	p.mu.Lock()
	keep := r.keep
	p.mu.Unlock()
	if keep != nil {
		goes.Now, goes.Left = keep.soFar, "What the script had saved is in "+keep.path+"."
	}
	return goes
}

// longestTask is how long a task follows one script at most: as long as a task may take.
const longestTask = 7 * 24 * time.Hour

// outcome says how an ended script ended, and notes that Claude was told. The page's mu is held.
func (r *scriptRun) outcome(which string) (said string, failed bool) {
	r.told = true
	took := r.ended.Sub(r.began).Round(time.Second)
	if r.err != nil {
		return fmt.Sprintf("The script%s ran for %s. %s.", which, took, sentence(r.err.Error())), true
	}
	return fmt.Sprintf("The script%s ended after %s.\n%s", which, took, r.said), false
}

// reload loads the page again. That is the only way to end a script that waits: Chromium stops only what runs at the moment.
func (p *webPage) reload() {
	ctx, cancel := context.WithTimeout(p.ctx, 10*time.Second)
	defer cancel()
	_, _ = chromedp.Call(ctx, cdppage.Reload, cdppage.ReloadParams{})
}

func checkTool(run func(context.Context, tools.Args) tools.Result) tools.Tool {
	return tools.Tool{
		Def: tools.Make(tools.Spec{
			Name: "browser_check", Title: "Check a Script",
			Description: "Gives the result of a script that browser_act left running in a page, waiting up to wait seconds for its end, or says that it still runs. " +
				"It answers without the page; the page can be used meanwhile.",
			Input: map[string]any{
				"page": tools.String("The page the script runs in, like p4k2"),
				"wait": tools.Integer("Seconds to wait for the script's end (0 to 180, default 30)"),
			},
			ReadOnly: true, OpenWorld: true, DeadlineMS: checkMS,
		}),
		Run: run,
	}
}

func (b *Browser) check(ctx context.Context, args tools.Args) tools.Result {
	name, err1 := args.String("page")
	wait, err2 := args.Int("wait", 30, 0, maxCheck)
	if err := errors.Join(err1, err2); err != nil {
		return tools.Failf("%v.", err)
	}
	p, err := b.page(name)
	if err != nil {
		return b.problem(nil, err)
	}
	p.touch()
	defer p.touch()
	runs := p.scripts()
	if len(runs) == 0 {
		return tools.Failf("No script runs in page %s, and none has ended there whose result you don't have.", p.name)
	}
	p.awaitOne(ctx, runs, time.Duration(wait)*time.Second)

	lines, failed, running := []string{}, 0, 0
	p.mu.Lock()
	for _, r := range runs {
		which := ""
		if len(runs) > 1 {
			which = fmt.Sprintf(" that begins %q", r.code)
		}
		if r.running() {
			running++
			said := fmt.Sprintf("The script%s is still running, for %s so far.", which, time.Since(r.began).Round(time.Second))
			if r.keep != nil {
				said += " " + r.keep.soFar()
			}
			lines = append(lines, said)
			continue
		}
		said, bad := r.outcome(which)
		if bad {
			failed++
		}
		lines = append(lines, said)
	}
	p.mu.Unlock()
	if asker, d := p.asking(); d != nil {
		lines = append(lines, asks(asker, d))
	} else if running > 0 && p.ctx.Err() == nil {
		lines = append(lines, "Check again with browser_check, page "+p.name+".")
	}
	answer := tools.Text(strings.Join(lines, "\n\n"))
	answer.IsError = failed > 0 && failed == len(runs)
	return answer
}

// awaitOne waits until one of the scripts ends that hadn't been told of, or the page asks something.
func (p *webPage) awaitOne(ctx context.Context, runs []*scriptRun, most time.Duration) {
	ctx, cancel := context.WithTimeout(ctx, most)
	defer cancel()
	look := time.NewTicker(100 * time.Millisecond)
	defer look.Stop()
	for {
		p.mu.Lock()
		news := slices.ContainsFunc(runs, func(r *scriptRun) bool { return !r.told && !r.running() })
		waits := slices.ContainsFunc(runs, (*scriptRun).running)
		p.mu.Unlock()
		if news || !waits || p.waiting() != nil {
			return
		}
		select {
		case <-ctx.Done():
			return
		case <-tools.WrapUp(ctx):
			return
		case <-look.C:
		}
	}
}

// freed stops a script left running that holds the page, so that the next call can use it. It says so, or "".
func (p *webPage) freed() string {
	if !p.working() || p.waiting() != nil || p.onItsWay() != "" || !free(p.ctx) {
		return ""
	}
	for _, r := range p.scripts() { // a script stopped after a wait never says that it ended
		r.stop(errHeld)
	}
	return " A script still running there held the page up, so it was stopped."
}

func (p *webPage) touch() {
	p.mu.Lock()
	p.used = time.Now()
	p.mu.Unlock()
}

func sentence(s string) string {
	if s = strings.TrimSuffix(s, "."); s != "" {
		s = strings.ToUpper(s[:1]) + s[1:]
	}
	return s
}
