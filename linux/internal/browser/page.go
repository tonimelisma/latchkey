package browser

import (
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/chromedp/cdproto/cdp"
	"github.com/chromedp/cdproto/dom"
	cdppage "github.com/chromedp/cdproto/page"
	"github.com/chromedp/cdproto/runtime"
	"github.com/chromedp/cdproto/target"
	"github.com/chromedp/chromedp"
)

//go:embed page.js
var pageScript string

// webPage is one page of Claude's: a tab of the browser.
type webPage struct {
	id     target.ID
	name   string
	logger *slog.Logger
	ctx    context.Context
	cancel context.CancelFunc

	turn chan struct{} // held by the one call working in the page
	asks chan struct{} // signalled when a dialog starts waiting for Claude

	mu      sync.Mutex
	used    time.Time
	title   string
	url     string
	loading bool // the page's own document is on its way

	dialog  *dialog   // waiting for Claude
	advance *answer   // Claude's answer to a dialog that hasn't come yet
	until   time.Time // how long advance holds; zero: while the action runs
	told    []string  // dialogs answered since the last answer to Claude

	acted   time.Time // Claude's last action began; zero: none in this page
	actEnds time.Time // until when it may start saves; zero: while it runs
	brought int       // the files it has started
	saves   []*save   // files Claude hasn't been told the end of

	pressed bool // the mouse button may be down in the page

	typedIn []*frame // frames that may still hold a password or code Latchkey typed

	numbers map[cdp.FrameID]int // a frame's number in references like f1e3
	frames  map[target.ID]context.Context
}

type dialog struct {
	kind    cdppage.DialogType
	message string
}

type answer struct {
	ok   bool
	text string
}

func (p *webPage) lastUsed() time.Time {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.used
}

// enter waits for the page to be free: calls work in it one at a time.
func (p *webPage) enter(ctx context.Context) error {
	select {
	case p.turn <- struct{}{}:
		p.mu.Lock()
		p.used = time.Now()
		p.mu.Unlock()
		return nil
	case <-p.ctx.Done():
		return errors.New("the page was closed")
	case <-ctx.Done():
		return errors.New("another call is still working in this page, so nothing was done")
	}
}

func (p *webPage) leave() { <-p.turn }

// event follows the page's dialogs and loading. It runs on the goroutine that reads Chromium's
// messages, so it sends nothing itself.
func (p *webPage) event(ev any) {
	switch e := ev.(type) {
	case *cdppage.EventFrameStartedLoading:
		p.setLoading(e.FrameID, true)
	case *cdppage.EventFrameStoppedLoading:
		p.setLoading(e.FrameID, false)
	case *cdppage.EventJavascriptDialogOpening:
		p.asked(e)
	case *cdppage.EventJavascriptDialogClosed:
		p.mu.Lock()
		p.dialog = nil
		p.mu.Unlock()
	}
}

func (p *webPage) setLoading(frame cdp.FrameID, on bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.id == "" || string(frame) == string(p.id) { // a page's own frame has the tab's ID
		p.loading = on
	}
}

func (p *webPage) asked(e *cdppage.EventJavascriptDialogOpening) {
	p.mu.Lock()
	defer p.mu.Unlock()
	said := fmt.Sprintf("%q", oneLine(e.Message, 500))
	switch {
	case e.Type == cdppage.DialogTypeAlert:
		p.told = append(p.told, "The page showed an alert, now dismissed: "+said)
		go p.reply(answer{ok: true})
	case e.Type == cdppage.DialogTypeBeforeunload:
		p.told = append(p.told, "The page asked whether to leave it; it was left.")
		go p.reply(answer{ok: true})
	case p.advance != nil && (p.until.IsZero() || time.Now().Before(p.until)):
		a := *p.advance
		p.advance = nil
		p.told = append(p.told, fmt.Sprintf("The page asked (%s) %s; answered %s, as you said in advance.", e.Type, said, a))
		go p.reply(a)
	default:
		d := &dialog{kind: e.Type, message: e.Message}
		p.dialog = d
		select {
		case p.asks <- struct{}{}:
		default:
		}
		time.AfterFunc(dialogWait, func() {
			p.mu.Lock()
			waiting := p.dialog == d
			if waiting {
				p.dialog = nil
				p.told = append(p.told, fmt.Sprintf("The page asked (%s) %s; nobody answered for %d minutes, so it got Cancel.", d.kind, said, int(dialogWait.Minutes())))
			}
			p.mu.Unlock()
			if waiting {
				p.reply(answer{})
			}
		})
	}
}

func (a answer) String() string {
	if !a.ok {
		return "Cancel"
	}
	return "OK"
}

func (p *webPage) reply(a answer) {
	ctx, cancel := context.WithTimeout(p.ctx, 5*time.Second)
	defer cancel()
	_, _ = chromedp.Call(ctx, cdppage.HandleJavaScriptDialog, cdppage.HandleJavaScriptDialogParams{Accept: a.ok, PromptText: a.text})
}

// waiting is the dialog that waits for Claude, if any.
func (p *webPage) waiting() *dialog {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.dialog
}

// errAsked ends a step because the page now waits for Claude's answer to a dialog. Until then
// Chromium answers nothing about the page.
var errAsked = errors.New("the page asks something")

// do runs one step in the page, ended early by a dialog that needs Claude.
func (p *webPage) do(ctx context.Context, step func(ctx context.Context) error) error {
	select { // a signal left from a dialog that is over
	case <-p.asks:
	default:
	}
	if p.waiting() != nil {
		return errAsked
	}
	c, cancel := within(p.ctx, ctx)
	defer cancel()
	done := make(chan error, 1)
	go func() { done <- step(c) }()
	select {
	case err := <-done:
		if p.waiting() != nil {
			return errAsked
		}
		if err != nil && ctx.Err() != nil {
			return ctx.Err()
		}
		return err
	case <-p.asks:
		return errAsked
	case <-ctx.Done():
		return ctx.Err()
	}
}

// frame is a document Latchkey reads on its own: the page's, or that of a frame the document
// around it can't read (another site's, or another host of the same site).
type frame struct {
	session context.Context // the target it runs in
	id      cdp.FrameID
	number  int    // 0: the page itself
	host    string // whose frame it is
	// parent is the first frame of the target that shows this one; nil for the page itself.
	parent *frame
	// embeds is the frame that shows this one, for a frame that runs in a target of its own.
	embeds cdp.FrameID
}

func ptr[T any](v T) *T { return &v }

// world is Latchkey's own JavaScript world in the frame. Asked for again it is the same one.
func (f *frame) world(c context.Context) (runtime.ExecutionContextID, error) {
	w, err := chromedp.Call(c, cdppage.CreateIsolatedWorld, cdppage.CreateIsolatedWorldParams{FrameID: f.id, WorldName: "latchkey"})
	if err != nil {
		return 0, err
	}
	return w.ExecutionContextID, nil
}

// call runs one of page.js's operations in the frame, in Latchkey's own JavaScript world.
func (f *frame) call(ctx context.Context, out any, op string, args ...any) error {
	c, cancel := within(f.session, ctx)
	defer cancel()
	world, err := f.world(c)
	if err != nil {
		return err
	}
	if args == nil {
		args = []any{}
	}
	params, err := json.Marshal(args)
	if err != nil {
		return err
	}
	res, err := chromedp.Call(c, runtime.Evaluate, runtime.EvaluateParams{
		Expression: strings.TrimSpace(pageScript) + "(" + strconv.Quote(op) + ", " + string(params) + ")",
		ContextID:  world, ReturnByValue: ptr(true), Silent: ptr(true),
	})
	if err != nil {
		return err
	}
	if res.ExceptionDetails != nil {
		why := res.ExceptionDetails.Text
		if res.ExceptionDetails.Exception != nil {
			why += " " + res.ExceptionDetails.Exception.Description
		}
		return fmt.Errorf("Latchkey's page script failed (%s): %s", op, oneLine(why, 300)) //nolint:staticcheck // a name
	}
	var text string
	if err := json.Unmarshal([]byte(res.Result.Value), &text); err != nil {
		return err
	}
	return json.Unmarshal([]byte(text), out)
}

func (p *webPage) main() *frame {
	return &frame{session: p.ctx, id: cdp.FrameID(p.id)}
}

// allFrames finds the page's document and every frame's that has to be read on its own.
func (p *webPage) allFrames(ctx context.Context) (frames []*frame, complete bool) {
	top := p.main()
	out := []*frame{top}
	sessions := map[cdp.FrameID]*frame{} // every frame of the page, by the target's first frame
	complete = p.walk(ctx, top, sessions, &out)
	c, cancel := within(p.ctx, ctx)
	defer cancel()
	infos, err := chromedp.Targets(c)
	if err != nil {
		return out, false
	}
	for added := true; added && len(out) <= maxFrames; {
		added = false
		for _, i := range infos {
			id := cdp.FrameID(i.TargetID)
			parent := sessions[i.ParentFrameID]
			if i.Type != "iframe" || parent == nil || sessions[id] != nil {
				continue
			}
			s, err := p.session(ctx, i.TargetID)
			if err != nil {
				sessions[id] = top // looked at; not to be tried again
				complete = false
				continue
			}
			f := &frame{session: s, id: id, host: hostOf(i.URL), number: p.number(id), parent: parent, embeds: i.ParentFrameID}
			out = append(out, f)
			complete = p.walk(ctx, f, sessions, &out) && complete
			added = true
		}
	}
	return out, complete && len(out) <= maxFrames
}

// maxFrames is the most frames looked into: pages with ads can have hundreds.
const maxFrames = 25

func (p *webPage) number(id cdp.FrameID) int {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.numbers[id] == 0 {
		p.numbers[id] = len(p.numbers) + 1
	}
	return p.numbers[id]
}

// walk notes every frame that runs in root's target, and adds those its parent can't read. It reports
// whether it could look into all of them.
func (p *webPage) walk(ctx context.Context, root *frame, sessions map[cdp.FrameID]*frame, out *[]*frame) bool {
	sessions[root.id] = root
	c, cancel := within(root.session, ctx)
	defer cancel()
	tree, err := chromedp.Call(c, cdppage.GetFrameTree, cdp.Empty{})
	if err != nil || tree.FrameTree == nil {
		return false
	}
	all := true
	var visit func(t *cdppage.FrameTree)
	visit = func(t *cdppage.FrameTree) {
		for _, child := range t.ChildFrames {
			if child.Frame == nil || len(*out) > maxFrames {
				all = false
				continue
			}
			sessions[child.Frame.ID] = root
			f := &frame{session: root.session, id: child.Frame.ID, host: hostOf(child.Frame.URL), parent: root}
			var joined bool
			err := f.call(ctx, &joined, "joined")
			all = all && err == nil
			if err == nil && !joined {
				f.number = p.number(f.id)
				*out = append(*out, f)
			}
			visit(child)
		}
	}
	visit(tree.FrameTree)
	return all
}

// session is the connection to a frame that runs in a process of its own.
func (p *webPage) session(ctx context.Context, id target.ID) (context.Context, error) {
	p.mu.Lock()
	s := p.frames[id]
	p.mu.Unlock()
	if s != nil && s.Err() == nil {
		return s, nil
	}
	s, cancel := chromedp.NewContext(p.ctx, chromedp.WithTargetID(id), chromedp.WithDetachOnCancel(), chromedp.WithRuntimeDisabled())
	done := make(chan error, 1)
	go func() { done <- chromedp.Do(s) }()
	select {
	case err := <-done:
		if err != nil {
			cancel()
			return nil, err
		}
	case <-ctx.Done():
		cancel()
		return nil, ctx.Err()
	}
	p.mu.Lock()
	p.frames[id] = s // ends with the page's own context
	p.mu.Unlock()
	return s, nil
}

// offset is where the frame's own view starts in the page's view, scrolled into sight.
func (f *frame) offset(ctx context.Context) (x, y float64, err error) {
	if f.parent == nil {
		return 0, 0, nil
	}
	c, cancel := within(f.parent.session, ctx)
	defer cancel()
	owner, err := chromedp.Call(c, dom.GetFrameOwner, dom.GetFrameOwnerParams{FrameID: f.id})
	if err != nil {
		return 0, 0, err
	}
	if _, err := chromedp.Call(c, dom.ScrollIntoViewIfNeeded, dom.ScrollIntoViewIfNeededParams{BackendNodeID: owner.BackendNodeID}); err != nil {
		return 0, 0, err
	}
	box, err := chromedp.Call(c, dom.GetBoxModel, dom.GetBoxModelParams{BackendNodeID: owner.BackendNodeID})
	if err != nil {
		return 0, 0, err
	}
	if box.Model == nil || len(box.Model.Content) < 2 {
		return 0, 0, errors.New("the frame isn't shown")
	}
	px, py, err := f.parent.offset(ctx)
	return box.Model.Content[0] + px, box.Model.Content[1] + py, err
}

var refForm = regexp.MustCompile(`^(?:f([0-9]{1,4}))?(e[0-9]{1,9})$`)

// find gives the frame a reference names, and the reference within it.
func (p *webPage) find(ctx context.Context, ref string) (*frame, string, error) {
	m := refForm.FindStringSubmatch(strings.TrimSpace(ref))
	if m == nil {
		return nil, "", fmt.Errorf("%q isn't a reference from browser_look, like e12 or f1e3", ref)
	}
	if m[1] == "" {
		return p.main(), m[2], nil
	}
	n, _ := strconv.Atoi(m[1])
	frames, _ := p.allFrames(ctx)
	for _, f := range frames {
		if f.number == n {
			return f, m[2], nil
		}
	}
	return nil, "", fmt.Errorf("the frame of %s %w", ref, errGone)
}

func hostOf(address string) string {
	if u, err := url.Parse(address); err == nil && u.Host != "" {
		return u.Host
	}
	return "another site"
}

// oneLine is text of a page's, bounded and on one line.
func oneLine(s string, most int) string {
	r := []rune(strings.Join(strings.Fields(s), " "))
	if len(r) > most {
		return string(r[:most]) + cutMark
	}
	return string(r)
}
