package browser

import (
	"context"
	"fmt"
	"math/rand/v2"
	"net/url"
	"sync"
	"time"

	"github.com/chromedp/cdproto/cdp"
	"github.com/chromedp/cdproto/fetch"
	"github.com/chromedp/cdproto/network"
	"github.com/chromedp/chromedp"
	"golang.org/x/net/publicsuffix"
)

// The pause between pages that Claude names with a script (FR-1769). Claude's loop can't be trusted to keep it, so
// Chromium holds each page that the script asks for until Latchkey lets it go. What the page's own scripts ask for goes on
// at once: a page that waits for its own parts would break.

const (
	// knownWithin is how long to wait for Chromium to say who asked for a page that it holds.
	knownWithin = 2 * time.Second
	// arrivesWithin is how long a page may take until the next one's pause begins all the same.
	arrivesWithin = 30 * time.Second
	// maxPause is the longest pause, in seconds: a day.
	maxPause = 86_400
)

// pause is the shortest and the longest time between two pages.
type pause struct{ least, most time.Duration }

func (w pause) next() time.Duration {
	if w.most <= w.least {
		return w.least
	}
	return w.least + rand.N(w.most-w.least+1) //nolint:gosec // not a secret
}

func (w pause) String() string {
	least, most := w.least.Seconds(), w.most.Seconds()
	if most <= least {
		return fmt.Sprintf("%g seconds", least)
	}
	return fmt.Sprintf("%g to %g seconds", least, most)
}

// visit is when a site last gave a page, in any of Claude's pages.
type visit struct {
	turn chan struct{} // held while a page is on its way, so that pages come one by one
	mu   sync.Mutex
	last time.Time
}

func (v *visit) now() {
	v.mu.Lock()
	v.last = time.Now()
	v.mu.Unlock()
}

// of is the clock of an address's site: all hosts of example.com share one.
func (s *visits) of(address string) *visit {
	host := address
	if u, err := url.Parse(address); err == nil {
		host = u.Hostname()
	}
	if site, err := publicsuffix.EffectiveTLDPlusOne(host); err == nil {
		host = site
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.sites == nil {
		s.sites = map[string]*visit{}
	}
	v := s.sites[host]
	if v == nil {
		v = &visit{turn: make(chan struct{}, 1)}
		s.sites[host] = v
	}
	return v
}

type visits struct {
	mu    sync.Mutex
	sites map[string]*visit
}

// pace is the pause in one document of a page, from the first script that names one until the page goes elsewhere: a
// script can leave a loop running after its own end.
type pace struct {
	pause pause
	got   int                                 // pages let go
	mine  map[network.RequestID]bool          // whether Claude's script asked for it
	ended map[network.RequestID]chan struct{} // closed when a page let go has come
}

// paces has Chromium hold what the page asks for, from now until it goes elsewhere. It gives the pace
// and how many pages scripts got in it so far.
func (p *webPage) paces(ctx context.Context, w pause) (*pace, int, error) {
	p.holding.Lock()
	defer p.holding.Unlock()
	p.mu.Lock()
	began := p.pace == nil
	if began {
		p.pace = &pace{mine: map[network.RequestID]bool{}, ended: map[network.RequestID]chan struct{}{}}
	}
	p.pace.pause = w
	now, got := p.pace, p.pace.got
	p.mu.Unlock()
	if !began {
		return now, got, nil
	}
	err := p.intercept(ctx)
	if err != nil {
		p.mu.Lock()
		p.pace = nil
		p.mu.Unlock()
	}
	return now, got, err
}

// paceEnds is called when the page has gone elsewhere, on the goroutine that reads Chromium's messages.
func (p *webPage) paceEnds() {
	p.mu.Lock()
	had := p.pace != nil
	p.pace = nil
	p.mu.Unlock()
	if !had {
		return
	}
	go func() {
		p.holding.Lock()
		defer p.holding.Unlock()
		_ = p.intercept(p.ctx)
	}()
}

// holdAnswers has Chromium hold what the server answers for a document, or no longer.
func (p *webPage) holdAnswers(ctx context.Context, on bool) error {
	p.holding.Lock()
	defer p.holding.Unlock()
	p.saving = on
	return p.intercept(ctx)
}

// intercept tells Chromium what to hold in the page: it has one list for all who want something held. The caller has p.holding.
func (p *webPage) intercept(ctx context.Context) error {
	p.mu.Lock()
	paced := p.pace != nil
	p.mu.Unlock()
	var patterns []*fetch.RequestPattern
	if paced {
		for _, kind := range []network.ResourceType{network.ResourceTypeDocument, network.ResourceTypeXHR, network.ResourceTypeFetch} {
			patterns = append(patterns, &fetch.RequestPattern{URLPattern: "*", ResourceType: kind, RequestStage: fetch.RequestStageRequest})
		}
	}
	if p.saving {
		patterns = append(patterns, &fetch.RequestPattern{ResourceType: network.ResourceTypeDocument, RequestStage: fetch.RequestStageResponse})
	}
	if patterns == nil {
		_, err := chromedp.Call(ctx, fetch.Disable, cdp.Empty{})
		return err
	}
	_, err := chromedp.Call(ctx, fetch.Enable, fetch.EnableParams{Patterns: patterns})
	return err
}

// answered reports whether a held request already has the server's answer: then a save holds it, and else a pause.
func answered(e *fetch.EventRequestPaused) bool {
	return e.ResponseStatusCode != 0 || e.ResponseErrorReason != ""
}

// pacing follows who asks for what, and lets held pages go when it is their time. It runs on the goroutine that reads
// Chromium's messages, so it sends nothing itself.
func (p *webPage) pacing(ev any) {
	over := func(id network.RequestID) {
		p.mu.Lock()
		defer p.mu.Unlock()
		if p.pace == nil {
			return
		}
		delete(p.pace.mine, id)
		if done := p.pace.ended[id]; done != nil {
			close(done)
			delete(p.pace.ended, id)
		}
	}
	switch e := ev.(type) {
	case *network.EventRequestWillBeSent:
		p.mu.Lock()
		if p.pace != nil {
			p.pace.mine[e.RequestID] = byScript(e.Initiator)
		}
		p.mu.Unlock()
	case *network.EventLoadingFinished:
		over(e.RequestID)
	case *network.EventLoadingFailed:
		over(e.RequestID)
	case *fetch.EventRequestPaused:
		if !answered(e) {
			go p.letPass(e)
		}
	}
}

// byScript reports whether a script of Claude's asked: the page's own come from an address, and Claude's from none.
func byScript(i *network.Initiator) bool {
	if i == nil {
		return false
	}
	for s := i.Stack; s != nil; s = s.Parent {
		for _, f := range s.CallFrames {
			if f.URL == "" {
				return true
			}
		}
	}
	return false
}

// letPass lets a held request go: a page that Claude's script asked for when its site's pause is over, any other at once.
func (p *webPage) letPass(e *fetch.EventRequestPaused) {
	pass := func() bool {
		_, err := chromedp.Call(p.ctx, fetch.ContinueRequest, fetch.ContinueRequestParams{RequestID: e.RequestID})
		return err == nil
	}
	// A redirect is still the same page.
	if e.RedirectedRequestID != "" || !p.asksForPage(e.NetworkID) {
		pass()
		return
	}
	v := p.visits.of(e.Request.URL)
	select {
	case v.turn <- struct{}{}:
	case <-p.ctx.Done():
		return
	}
	defer func() { <-v.turn }()
	since := time.Now()
	p.mu.Lock()
	pc := p.pace
	p.mu.Unlock()
	if pc != nil {
		v.mu.Lock()
		left := time.Duration(0)
		if !v.last.IsZero() {
			left = time.Until(v.last.Add(pc.pause.next()))
		}
		v.mu.Unlock()
		select {
		case <-time.After(left):
		case <-p.ctx.Done():
			return
		}
	}
	came := make(chan struct{})
	p.mu.Lock()
	if p.pace != nil {
		p.pace.ended[e.NetworkID] = came
	}
	if pc != nil {
		pc.got++
	}
	p.mu.Unlock()
	v.now()
	if !pass() {
		return
	}
	p.logger.Debug("held a page back for the pause", "held", time.Since(since).Round(time.Millisecond))
	select {
	case <-came:
	case <-time.After(arrivesWithin):
	case <-p.ctx.Done():
	}
	v.now()
}

// asksForPage reports whether Claude's script asked for a held request. Where Chromium doesn't say who did, it counts as
// Claude's, so that the pause is never shorter than named.
func (p *webPage) asksForPage(id network.RequestID) bool {
	for began := time.Now(); time.Since(began) < knownWithin; {
		p.mu.Lock()
		paced, mine, known := p.pace != nil, false, false
		if paced {
			mine, known = p.pace.mine[id]
		}
		p.mu.Unlock()
		if !paced || known {
			return paced && mine
		}
		select {
		case <-time.After(5 * time.Millisecond):
		case <-p.ctx.Done():
			return false
		}
	}
	return true
}

// gotPages says what a script got, for Claude, who else would tell the owner the pause it only meant to keep.
func gotPages(got int, w pause) string {
	switch got {
	case 0:
		return "The script got no page."
	case 1:
		return "The script got 1 page."
	}
	return fmt.Sprintf("The script got %d pages, with %s between them, kept by Latchkey.", got, w)
}
