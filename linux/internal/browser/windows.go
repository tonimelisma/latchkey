package browser

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/chromedp/cdproto/cdp"
	cdppage "github.com/chromedp/cdproto/page"
	"github.com/chromedp/cdproto/runtime"
	"github.com/chromedp/cdproto/target"
	"github.com/chromedp/chromedp"
)

// A window that a page opened can ask something before chromedp's connection to it is made: that takes a row of steps that
// the page's own process must answer, and it answers none while a question waits. Chromium's main process still does, but
// tells of a question only to a connection that was there before it came. So Chromium holds every new tab for a moment,
// until Latchkey has a second connection to it that needs only the main process, its guard. All the window's questions and
// their answers go through the guard, so that none is taken twice.
//
// chromedp can't send over a connection it didn't make, and only the one that holds a tab can let it go. So Latchkey has a
// line of its own to the browser, and sends whole messages over it.

// overLine is a message for a connection made with the protocol's older kind of session. The protocol calls the command
// deprecated, so cdproto leaves it out.
type overLine struct {
	Message   string           `json:"message"`
	SessionID target.SessionID `json:"sessionId"`
}

var sendOverLine = cdp.Command[overLine, cdp.Empty]{Method: "Target.sendMessageToTarget"}

// lineMessage is what goes over the line: a command, or a reply or an event. SessionID says which tab's it is; the browser's own have none.
type lineMessage struct {
	ID        int              `json:"id,omitempty"`
	SessionID target.SessionID `json:"sessionId,omitempty"`
	Method    string           `json:"method,omitempty"`
	Params    json.RawMessage  `json:"params,omitempty"`
}

// guardWithin is how long making the line, or sending over it, may take; Chromium's main process answers in milliseconds.
const guardWithin = 5 * time.Second

// openLine makes the line, and Chromium hold new tabs for it. Without it, a window's questions come over chromedp's connection.
func (b *Browser) openLine(root context.Context) error {
	ctx, cancel := context.WithTimeout(root, guardWithin)
	defer cancel()
	browser, err := chromedp.CallBrowser(ctx, target.GetTargetInfo, target.GetTargetInfoParams{})
	if err != nil {
		return err
	}
	line, err := chromedp.CallBrowser(ctx, target.AttachToTarget, target.AttachToTargetParams{TargetID: browser.TargetInfo.TargetID})
	if err != nil {
		return err
	}
	b.mu.Lock()
	b.line = line.SessionID
	b.mu.Unlock()
	if err := chromedp.ListenBrowser(root, func(ev any) {
		if e, ok := ev.(*target.EventReceivedMessageFromTarget); ok && e.SessionID == line.SessionID {
			b.overheard(root, line.SessionID, e.Message)
		}
	}); err != nil {
		return err
	}
	return tell(ctx, line.SessionID, "", target.CommandSetAutoAttach, target.SetAutoAttachParams{
		AutoAttach: true, WaitForDebuggerOnStart: true, Flatten: ptr(true), Filter: target.Filter{{Type: "page"}},
	})
}

// tell sends a command over the line, for a tab or for the browser itself, without waiting for its result.
func tell(ctx context.Context, line, tab target.SessionID, method string, params any) error {
	raw, err := json.Marshal(params)
	if err != nil {
		return err
	}
	message, err := json.Marshal(lineMessage{ID: 1, SessionID: tab, Method: method, Params: raw})
	if err != nil {
		return err
	}
	_, err = chromedp.CallBrowser(ctx, sendOverLine, overLine{Message: string(message), SessionID: line})
	return err
}

// overheard takes a message from the line. It runs on the goroutine that reads Chromium's messages, so it sends nothing
// itself, and a window is known here before Chromium lets it do anything.
func (b *Browser) overheard(root context.Context, line target.SessionID, message string) {
	var m lineMessage
	if json.Unmarshal([]byte(message), &m) != nil {
		return
	}
	switch {
	case m.SessionID != "":
		b.mu.Lock()
		q := b.guards[m.SessionID]
		b.mu.Unlock()
		if q != nil {
			q.heard(m)
		}
	case m.Method == target.AttachedToTarget.Method:
		var e target.EventAttachedToTarget
		if json.Unmarshal(m.Params, &e) != nil || e.TargetInfo == nil || !e.WaitingForDebugger {
			return
		}
		go b.release(root, line, e.SessionID, b.opened(root, line, &e))
	case m.Method == target.DetachedFromTarget.Method:
		var e target.EventDetachedFromTarget
		if json.Unmarshal(m.Params, &e) != nil {
			return
		}
		b.mu.Lock()
		q := b.guards[e.SessionID]
		delete(b.guards, e.SessionID)
		if q != nil && b.windows[q.id] == q { // gone before it was taken over, as one that turned into a file
			delete(b.windows, q.id)
			go q.cancel()
		}
		b.mu.Unlock()
	}
}

// opened notes a window that a page opened; nil when it is another tab, such as one Latchkey opens.
func (b *Browser) opened(root context.Context, line target.SessionID, e *target.EventAttachedToTarget) *webPage {
	opener := e.TargetInfo.OpenerID
	if opener == "" {
		return nil
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	from := b.windows[opener] // one that wasn't taken over yet can open another
	for _, p := range b.pages {
		if p.id == opener {
			from = p
		}
	}
	if from == nil {
		return nil
	}
	q := b.newPage(root, e.TargetInfo.TargetID, from)
	q.guard = func(ctx context.Context, method string, params any) error {
		return tell(ctx, line, e.SessionID, method, params)
	}
	b.windows[q.id], b.guards[e.SessionID] = q, q
	return q
}

// release lets a new tab go, after readying the guard of a window that a page opened.
func (b *Browser) release(root context.Context, line, tab target.SessionID, q *webPage) {
	ctx, cancel := context.WithTimeout(root, guardWithin)
	defer cancel()
	var err error
	if q != nil {
		err = q.guard(ctx, cdppage.CommandEnable, struct{}{})
	}
	err = errors.Join(err, tell(ctx, line, tab, runtime.CommandRunIfWaitingForDebugger, struct{}{}))
	if err != nil && root.Err() == nil {
		b.opts.Logger.Warn("a new tab may be held up", "err", err)
	}
}

// heard takes a message of the window's guard, of which only the questions matter.
func (p *webPage) heard(m lineMessage) {
	switch m.Method {
	case cdppage.JavascriptDialogOpening.Method:
		var e cdppage.EventJavascriptDialogOpening
		if err := json.Unmarshal(m.Params, &e); err != nil {
			p.logger.Warn("a window's question couldn't be read", "err", err)
			return
		}
		p.asked(&e)
	case cdppage.JavascriptDialogClosed.Method:
		p.answered()
	}
}

// connect makes chromedp's connection to the page's tab. It returns as soon as the page asks something, as the rest of
// the connection has to wait for the answer: ready closes once it is made.
func (b *Browser) connect(ctx context.Context, p *webPage) error {
	// The tab lives as long as the context of its first run, so that is the page's own; ctx only
	// ends the wait.
	done := make(chan error, 1)
	go func() {
		err := chromedp.Do(p.ctx)
		if err == nil {
			close(p.ready)
		}
		done <- err
	}()
	for p.waiting() == nil {
		select {
		case err := <-done:
			return err
		case <-p.asks:
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	go func() {
		if err := <-done; err != nil {
			if p.ctx.Err() == nil {
				b.opts.Logger.Warn("a window that asked something couldn't be connected to", "err", err)
			}
			b.drop(p)
		}
	}()
	return nil
}

// awaitReady waits until the page's connection is made.
func (p *webPage) awaitReady(ctx context.Context) error {
	select {
	case <-p.ready:
		return nil
	case <-p.ctx.Done():
		return errors.New("the page was closed")
	case <-ctx.Done():
		return ctx.Err()
	}
}
