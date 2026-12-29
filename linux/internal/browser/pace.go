package browser

import (
	"context"
	"crypto/rand"
	"fmt"
	"math/big"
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
	// asksNoMore is how long a script must have asked for nothing more, after its last value, to have ended.
	asksNoMore = 300 * time.Millisecond
	// maxPause is the most seconds that a time.Duration has room for, roundly.
	maxPause = 1e9
)

// pause is the shortest and the longest time between two pages.
type pause struct{ least, most time.Duration }

func (w pause) next() time.Duration {
	if w.most <= w.least {
		return w.least
	}
	n, err := rand.Int(rand.Reader, big.NewInt(int64(w.most-w.least)+1))
	if err != nil {
		return w.most
	}
	return w.least + time.Duration(n.Int64())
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
// script can leave a loop running after its last value. The page's mu guards what changes.
type pace struct {
	pause pause
	got   int                                 // pages let go
	mine  map[network.RequestID]bool          // whether Claude's script asked for it
	open  map[network.RequestID]chan struct{} // what Claude's script asked for; closed when it has come or is given up
	asked time.Time                           // when Claude's script last asked, or got, something
	over  chan struct{}                       // closed when the page goes elsewhere
	held  sync.WaitGroup                      // what Chromium holds
}

// paces has Chromium hold what the page asks for, from now until it goes elsewhere. It gives the pace
// and how many pages scripts got in it so far.
func (p *webPage) paces(ctx context.Context, w pause) (*pace, int, error) {
	p.holding.Lock()
	defer p.holding.Unlock()
	p.mu.Lock()
	began := p.pace == nil
	if began {
		p.pace = &pace{mine: map[network.RequestID]bool{}, open: map[network.RequestID]chan struct{}{}, over: make(chan struct{})}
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
	was := p.pace
	p.pace = nil
	p.mu.Unlock()
	if was == nil {
		return
	}
	close(was.over)
	go func() {
		was.held.Wait() // Chromium would let go what it still holds, all at once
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
	switch e := ev.(type) {
	case *network.EventRequestWillBeSent:
		p.mu.Lock()
		defer p.mu.Unlock()
		if p.pace == nil {
			return
		}
		mine := byScript(e.Type, e.Initiator)
		p.pace.mine[e.RequestID] = mine
		if mine && p.pace.open[e.RequestID] == nil { // a redirect is sent again
			p.pace.open[e.RequestID] = make(chan struct{})
			p.pace.asked = time.Now()
		}
	case *network.EventLoadingFinished:
		p.settled(e.RequestID)
	case *network.EventLoadingFailed:
		p.settled(e.RequestID)
	case *fetch.EventRequestPaused:
		if answered(e) {
			return
		}
		p.mu.Lock()
		pc := p.pace
		if pc != nil {
			pc.held.Add(1)
		}
		p.mu.Unlock()
		go func() {
			if pc != nil {
				defer pc.held.Done()
			}
			p.letPass(e, pc)
		}()
	}
}

// settled notes that a request has ended.
func (p *webPage) settled(id network.RequestID) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.pace == nil {
		return
	}
	delete(p.pace.mine, id)
	if done := p.pace.open[id]; done != nil {
		close(done)
		delete(p.pace.open, id)
		p.pace.asked = time.Now()
	}
}

// byScript reports whether a script of Claude's asked for a page. The page's own come from an address, and Claude's from
// none. A fetch that a Promise calls by itself has no line of code at all, and then it counts as Claude's.
func byScript(kind network.ResourceType, i *network.Initiator) bool {
	fetched := kind == network.ResourceTypeXHR || kind == network.ResourceTypeFetch
	if i == nil || !fetched && kind != network.ResourceTypeDocument {
		return false
	}
	lines := false
	for s := i.Stack; s != nil; s = s.Parent {
		for _, f := range s.CallFrames {
			if f.URL == "" {
				return true
			}
			lines = true
		}
	}
	return fetched && !lines
}

// letPass lets a held request go: a page that Claude's script asked for when its site's pause is over, any other at once.
// What a page that has gone elsewhere still asked for is broken off, as Chromium would have done.
func (p *webPage) letPass(e *fetch.EventRequestPaused, pc *pace) {
	pass := func() bool {
		_, err := chromedp.Call(p.ctx, fetch.ContinueRequest, fetch.ContinueRequestParams{RequestID: e.RequestID})
		return err == nil
	}
	// A redirect is still the same page, and what has no number comes from a worker of the page's.
	if pc == nil || e.RedirectedRequestID != "" || e.NetworkID == "" {
		pass()
		return
	}
	mine, came := p.asksForPage(pc, e.NetworkID)
	if !mine {
		pass()
		return
	}
	v := p.visits.of(e.Request.URL)
	since := time.Now()
	// waits reports whether something comes before the page is given up.
	waits := func(turn chan<- struct{}, over <-chan time.Time) bool {
		select {
		case turn <- struct{}{}:
			return true
		case <-over:
			return true
		case <-came:
		case <-pc.over:
		case <-p.ctx.Done():
		}
		return false
	}
	giveUp := func() {
		_, _ = chromedp.Call(p.ctx, fetch.FailRequest, fetch.FailRequestParams{RequestID: e.RequestID, ErrorReason: network.ErrorReasonAborted})
	}
	if !waits(v.turn, nil) {
		giveUp()
		return
	}
	defer func() { <-v.turn }()
	p.mu.Lock()
	between := pc.pause.next()
	p.mu.Unlock()
	v.mu.Lock()
	left := time.Duration(0)
	if !v.last.IsZero() {
		left = time.Until(v.last.Add(between))
	}
	v.mu.Unlock()
	if left > 0 && !waits(nil, time.After(left)) {
		giveUp()
		return
	}
	if !pass() {
		return
	}
	p.mu.Lock()
	pc.got++
	p.mu.Unlock()
	v.now()
	p.logger.Debug("held a page back for the pause", "held", time.Since(since).Round(time.Millisecond))
	if waits(nil, time.After(arrivesWithin)) {
		p.settled(e.NetworkID)
	}
	v.now()
}

// asksForPage reports whether Claude's script asked for a held request, and gives what closes when that has ended. Where
// Chromium doesn't say who did, it counts as Claude's, so that the pause is never shorter than named.
func (p *webPage) asksForPage(pc *pace, id network.RequestID) (bool, <-chan struct{}) {
	for began := time.Now(); time.Since(began) < knownWithin; {
		p.mu.Lock()
		mine, known := pc.mine[id]
		came := pc.open[id]
		p.mu.Unlock()
		if known {
			return mine, came
		}
		select {
		case <-time.After(5 * time.Millisecond):
		case <-pc.over:
			return true, nil
		case <-p.ctx.Done():
			return false, nil
		}
	}
	return true, nil
}

// quiet waits until Claude's scripts ask for nothing more: a loop that nobody awaits goes on after the script's last value.
func (p *webPage) quiet(ctx context.Context, pc *pace) {
	from := time.Now()
	for {
		p.mu.Lock()
		last := pc.asked
		open := len(pc.open)
		p.mu.Unlock()
		if last.Before(from) {
			last = from
		}
		if open == 0 && time.Since(last) >= asksNoMore {
			return
		}
		select {
		case <-time.After(20 * time.Millisecond):
		case <-pc.over:
			return
		case <-ctx.Done():
			return
		}
	}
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
