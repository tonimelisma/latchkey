package browser

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/chromedp/cdproto/cdp"
	cdppage "github.com/chromedp/cdproto/page"
	"github.com/chromedp/cdproto/target"
	"github.com/chromedp/chromedp"
)

// A window that a page opened can ask something before chromedp's connection to it is made: that takes a row of steps that
// the page's own process must answer, and it answers none while a question waits. Chromium's main process still does, but
// tells of a question only to a connection that was there before it came. So a window gets a second connection as soon as
// Chromium tells of it, its guard, which needs only the main process. All the window's questions and their answers go
// through the guard, so that none is taken twice.

// toSession is a message for a connection that chromedp doesn't know. chromedp opens connections of its own only with
// the steps above. The protocol calls the command deprecated, so cdproto leaves it out; where it's gone, there is no guard
// and the window's questions come over chromedp's connection.
type toSession struct {
	Message   string           `json:"message"`
	SessionID target.SessionID `json:"sessionId"`
}

var sendToSession = cdp.Command[toSession, cdp.Empty]{Method: "Target.sendMessageToTarget"}

// guardWithin is how long making a guard may take; Chromium's main process answers in a few milliseconds.
const guardWithin = 3 * time.Second

// tell sends a command over a guard, without waiting for its result.
func tell(ctx context.Context, guard target.SessionID, id int, method string, params any) error {
	message, err := json.Marshal(map[string]any{"id": id, "method": method, "params": params})
	if err != nil {
		return err
	}
	_, err = chromedp.CallBrowser(ctx, sendToSession, toSession{Message: string(message), SessionID: guard})
	return err
}

// windowEvent follows the windows that pages open. It runs on the goroutine that reads Chromium's messages, so it sends
// nothing itself, and a window is known here before any answer of Chromium's names it.
func (b *Browser) windowEvent(root context.Context, ev any) {
	switch e := ev.(type) {
	case *target.EventTargetCreated:
		if e.TargetInfo.Type != "page" || e.TargetInfo.OpenerID == "" {
			return
		}
		b.mu.Lock()
		defer b.mu.Unlock()
		opener := b.windows[e.TargetInfo.OpenerID] // one that wasn't taken over yet can open another
		for _, p := range b.pages {
			if p.id == e.TargetInfo.OpenerID {
				opener = p
			}
		}
		if opener == nil {
			return
		}
		q := b.newPage(root, e.TargetInfo.TargetID, opener)
		q.guarding = make(chan struct{})
		b.windows[q.id] = q
		go b.guard(root, q)
	case *target.EventTargetDestroyed:
		b.mu.Lock()
		defer b.mu.Unlock()
		for s, q := range b.guards {
			if q.id == e.TargetID {
				delete(b.guards, s)
			}
		}
		if q := b.windows[e.TargetID]; q != nil { // gone before it was taken over, as one that turned into a file
			delete(b.windows, e.TargetID)
			go q.cancel()
		}
	case *target.EventReceivedMessageFromTarget:
		b.mu.Lock()
		q := b.guards[e.SessionID]
		b.mu.Unlock()
		if q != nil {
			q.heard(e.Message)
		}
	}
}

// guard makes the window's guard.
func (b *Browser) guard(root context.Context, q *webPage) {
	defer close(q.guarding)
	ctx, cancel := context.WithTimeout(root, guardWithin)
	defer cancel()
	made, err := chromedp.CallBrowser(ctx, target.AttachToTarget, target.AttachToTargetParams{TargetID: q.id})
	if err == nil {
		b.mu.Lock()
		b.guards[made.SessionID] = q
		b.mu.Unlock()
		q.setGuard(made.SessionID)
		if err = tell(ctx, made.SessionID, 1, cdppage.CommandEnable, struct{}{}); err != nil {
			q.setGuard("")
			b.mu.Lock()
			delete(b.guards, made.SessionID)
			b.mu.Unlock()
		}
	}
	if err != nil && q.ctx.Err() == nil {
		b.opts.Logger.Warn("a window's first question may not be heard", "err", err)
	}
}

func (p *webPage) setGuard(s target.SessionID) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.guard = s
}

func (p *webPage) guarded() target.SessionID {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.guard
}

// heard takes a message of the window's guard, of which only the questions matter.
func (p *webPage) heard(message string) {
	var m struct {
		Method string          `json:"method"`
		Params json.RawMessage `json:"params"`
	}
	if json.Unmarshal([]byte(message), &m) != nil {
		return
	}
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
	if p.guarding != nil {
		select {
		case <-p.guarding: // chromedp's connection tells of no question then
		case <-ctx.Done():
			return ctx.Err()
		}
	}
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
