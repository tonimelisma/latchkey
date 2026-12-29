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
	"slices"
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

	ready chan struct{} // closed once the page's connection is made
	// guard sends a command over a window's other connection, which also tells of its questions (windows.go); nil: it has none.
	guard func(ctx context.Context, method string, params any) error

	mu      sync.Mutex
	used    time.Time
	title   string
	url     string
	loading bool   // the page's own document is on its way
	going   string // the address the page is on its way to, until it answers

	windows []*webPage // the tabs it opened
	opener  *webPage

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
	sender  *sender  // the button pressed to send it, until the page has been given time to read it

	runs   []*scriptRun // Claude's scripts whose result it hasn't had, and those told since the last one began
	latest string       // the page as the last answer had it that showed it from its beginning

	record *record // for problem reports

	visits  *visits    // when each site last gave a page, shared by all pages
	holding sync.Mutex // one change at a time of whether Chromium holds requests
	saving  bool       // whether it holds documents' answers, for a save; under holding
	pace    *pace      // the pause that a script of Claude's came with; nil: none in this document

	numbers map[string]int // the number of a frame's document in references like f1e3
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
	if p.working() {
		return time.Now()
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.used
}

// enter waits for the page to be free: calls work in it one at a time.
func (p *webPage) enter(ctx context.Context) error {
	select {
	case p.turn <- struct{}{}:
		p.touch()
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
	p.follow(ev, func() context.Context { return p.ctx }, false)
	p.pacing(ev)
	switch e := ev.(type) {
	case *cdppage.EventFrameStartedLoading:
		p.setLoading(e.FrameID, true)
	case *cdppage.EventFrameStoppedLoading:
		p.setLoading(e.FrameID, false)
		p.setGoing(e.FrameID, "")
	case *cdppage.EventFrameStartedNavigating:
		if e.NavigationType != cdppage.FrameStartedNavigatingNavigationTypeSameDocument && e.NavigationType != cdppage.FrameStartedNavigatingNavigationTypeHistorySameDocument {
			p.setGoing(e.FrameID, e.URL)
		}
	case *cdppage.EventFrameNavigated:
		p.setGoing(e.Frame.ID, "")
		if e.Frame.ParentID == "" {
			p.visits.of(e.Frame.URL).now()
			p.paceEnds()
		}
	case *cdppage.EventJavascriptDialogOpening:
		if p.guard == nil {
			p.asked(e)
		}
	case *cdppage.EventJavascriptDialogClosed:
		if p.guard == nil {
			p.answered()
		}
	}
}

// answered notes that no dialog waits any more.
func (p *webPage) answered() {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.dialog = nil
}

func (p *webPage) setLoading(frame cdp.FrameID, on bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.id == "" || string(frame) == string(p.id) { // a page's own frame has the tab's ID
		p.loading = on
	}
}

func (p *webPage) setGoing(frame cdp.FrameID, to string) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if string(frame) == string(p.id) {
		p.going = to
	}
}

func (p *webPage) address() string {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.url
}

// onItsWay is the address the page went on to and that hasn't answered yet.
func (p *webPage) onItsWay() string {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.going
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
		for q := p; q != nil; q = q.opener { // a window's question stops the page that opened it
			select {
			case q.asks <- struct{}{}:
			default:
			}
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
				p.emptyLater()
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
	params := cdppage.HandleJavaScriptDialogParams{Accept: a.ok, PromptText: a.text}
	if p.guard != nil {
		_ = p.guard(ctx, cdppage.CommandHandleJavaScriptDialog, params)
		return
	}
	_, _ = chromedp.Call(ctx, cdppage.HandleJavaScriptDialog, params)
}

// waiting is the dialog that waits for Claude, if any.
func (p *webPage) waiting() *dialog {
	_, d := p.asking()
	return d
}

// asking is the dialog that keeps the page from answering, and whose it is: its own, or that of a window it opened,
// which often runs in the same process.
func (p *webPage) asking() (*webPage, *dialog) {
	p.mu.Lock()
	d, windows := p.dialog, slices.Clone(p.windows)
	p.mu.Unlock()
	if d != nil {
		return p, d
	}
	for _, w := range windows {
		if w.ctx.Err() != nil {
			continue
		}
		if q, d := w.asking(); d != nil {
			return q, d
		}
	}
	return p, nil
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
	go func() {
		if err := p.awaitReady(c); err != nil {
			done <- err
			return
		}
		done <- step(c)
	}()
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
			f := &frame{session: s, id: id, host: hostOf(i.URL), number: p.number(id, ""), parent: parent, embeds: i.ParentFrameID}
			out = append(out, f)
			complete = p.walk(ctx, f, sessions, &out) && complete
			added = true
		}
	}
	return out, complete && len(out) <= maxFrames
}

// maxFrames is the most frames looked into: pages with ads can have hundreds.
const maxFrames = 25

// number tells the documents of the page's frames apart, so a reference ends with the document it was given in.
func (p *webPage) number(id cdp.FrameID, loader cdp.LoaderID) int {
	p.mu.Lock()
	defer p.mu.Unlock()
	key := string(id) + " " + string(loader)
	if p.numbers[key] == 0 {
		p.numbers[key] = len(p.numbers) + 1
	}
	return p.numbers[key]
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
	if root.parent != nil && tree.FrameTree.Frame != nil {
		root.number = p.number(root.id, tree.FrameTree.Frame.LoaderID)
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
				f.number = p.number(f.id, child.Frame.LoaderID)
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
	var cancel context.CancelFunc
	s, cancel = chromedp.NewContext(p.ctx, chromedp.WithTargetID(id), chromedp.WithDetachOnCancel(), chromedp.WithRuntimeDisabled(),
		chromedp.WithListener(func(ev any) { p.follow(ev, func() context.Context { return s }, true) }))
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

// surroundings is what the pages around a frame draw at a point of it.
type surroundings struct {
	Over  string  `json:"over"`  // something over the frame, which gets the click
	Shows float64 `json:"shows"` // how much of the frame shows through, from 0 to 1, with all it is drawn in
	X     float64 `json:"x"`     // the point in the view of the frame around it
	Y     float64 `json:"y"`
}

// aroundFrame runs on the element that shows a frame, and goes up to the document Latchkey reads.
// Properties are asked for by the prototypes' own getters: a form's fields hide the form's plain ones.
const aroundFrame = `function (x, y) {
  function own(proto, name, of) { return Object.getOwnPropertyDescriptor(proto, name).get.call(of); }
  // up is what n is drawn in: its slot, where it has one, or else its parent.
  function up(n) {
    var p = own(Node.prototype, 'parentNode', n);
    if (!p) return own(Node.prototype, 'nodeType', n) === 11 ? own(ShadowRoot.prototype, 'host', n) : null;
    if (own(Node.prototype, 'nodeType', p) !== 1) return p;
    var part = own(Element.prototype, 'shadowRoot', p) || (window.__lkClosed && window.__lkClosed.get(p));
    var slots = part ? DocumentFragment.prototype.querySelectorAll.call(part, 'slot') : [];
    for (var i = 0; i < slots.length; i++) if (slots[i].assignedNodes().indexOf(n) >= 0) return slots[i];
    return p;
  }
  function said(o) {
    var t = o instanceof HTMLElement ? own(HTMLElement.prototype, 'innerText', o) : own(Node.prototype, 'textContent', o);
    t = (own(Element.prototype, 'tagName', o).toLowerCase() + ' ' + (t || Element.prototype.getAttribute.call(o, 'aria-label') || '')).replace(/\s+/g, ' ').trim();
    return t.length > 80 ? t.slice(0, 80) + '\u2026' : t; // marked, so that a piece of a password there is found
  }
  var over = '', shows = 1;
  for (var f = this; f;) {
    var r = f.getBoundingClientRect();
    x += r.left + f.clientLeft;
    y += r.top + f.clientTop;
    for (var e = f; e && !over;) {
      var root = e.getRootNode(), part = own(Node.prototype, 'nodeType', root) === 11;
      var o = (part ? ShadowRoot : Document).prototype.elementFromPoint.call(root, x, y);
      if (o && o !== e && !e.contains(o)) over = said(o);
      e = part ? own(ShadowRoot.prototype, 'host', root) : null;
    }
    for (var n = f; n; n = up(n)) {
      var style = own(Node.prototype, 'nodeType', n) === 1 && getComputedStyle(n);
      if (style && style.display !== 'contents') shows *= +style.opacity;
    }
    var w = own(Document.prototype, 'defaultView', f.ownerDocument);
    f = w && w !== window ? w.frameElement : null;
  }
  return { over: over, shows: shows, x: x, y: y };
}`

// around looks at a point of the frame from the outside: page.js in it can't see what is drawn over the frame.
func (f *frame) around(ctx context.Context, x, y float64) (surroundings, error) {
	s := surroundings{Shows: 1}
	if f.parent == nil {
		return s, nil
	}
	c, cancel := within(f.parent.session, ctx)
	defer cancel()
	owner, err := chromedp.Call(c, dom.GetFrameOwner, dom.GetFrameOwnerParams{FrameID: f.id})
	if err != nil {
		return s, err
	}
	world, err := f.parent.world(c)
	if err != nil {
		return s, err
	}
	node, err := chromedp.Call(c, dom.ResolveNode, dom.ResolveNodeParams{BackendNodeID: owner.BackendNodeID, ExecutionContextID: world})
	if err != nil {
		return s, err
	}
	defer func() {
		_, _ = chromedp.Call(c, runtime.ReleaseObject, runtime.ReleaseObjectParams{ObjectID: node.Object.ObjectID})
	}()
	args := []*runtime.CallArgument{}
	for _, n := range []float64{x, y} {
		args = append(args, &runtime.CallArgument{Value: []byte(strconv.FormatFloat(n, 'f', -1, 64))})
	}
	res, err := chromedp.Call(c, runtime.CallFunctionOn, runtime.CallFunctionOnParams{
		FunctionDeclaration: aroundFrame, ObjectID: node.Object.ObjectID, Arguments: args, ReturnByValue: ptr(true), Silent: ptr(true),
	})
	if err != nil {
		return s, err
	}
	if res.ExceptionDetails != nil {
		return s, fmt.Errorf("Latchkey's page script failed (around): %s", oneLine(res.ExceptionDetails.Text, 300)) //nolint:staticcheck // a name
	}
	if err := json.Unmarshal([]byte(res.Result.Value), &s); err != nil {
		return s, err
	}
	up, err := f.parent.around(ctx, s.X, s.Y)
	if s.Over == "" {
		s.Over = up.Over
	}
	s.Shows *= up.Shows
	return s, err
}

var refForm = regexp.MustCompile(`^(?:f([0-9]{1,6}))?(e[0-9]{1,9})$`)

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
