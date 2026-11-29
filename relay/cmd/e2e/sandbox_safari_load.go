package main

import (
	"errors"
	"fmt"
	"strings"
	"sync"
	"time"

	"github.com/tonimelisma/latchkey/relay/internal/e2erelay"
)

// Problem reports of 2026-11-28 (Mac app 0.8.266, unlocked): a background Safari tab of Claude's
// (after sign_in_again) stopped answering while the Mac's owner used Safari, and Safari's scripting
// wedged again within a minute of being relaunched. These checks play both in the copy (never on
// the owner's Safari) and print each slow call's steps from Latchkey's log (spec 005 FR-492), so a
// run says where the time went. They fail only on what the rules forbid: an answer past the
// relay's 30 s (Constitution II), or a stop called Safari's problem (FR-491).

// loadCall is one timed call of a check.
type loadCall struct {
	what  string
	took  time.Duration
	isErr bool
	text  string
}

// The span of each run of timed calls, and the pause between them.
const (
	loadSpan  = 45 * time.Second
	loadEvery = 3 * time.Second
)

// timedCalls calls `tool` with `args` every loadEvery for loadSpan, timing each answer.
func (s *sandbox) timedCalls(what, tool string, args map[string]any) []loadCall {
	var out []loadCall
	end := time.Now().Add(loadSpan)
	for time.Now().Before(end) {
		start := time.Now()
		res, err := s.m.call(tool, args)
		c := loadCall{what: what, took: time.Since(start)}
		switch {
		case err != nil:
			c.isErr, c.text = true, err.Error()
		default:
			c.isErr, c.text = res.IsError, e2erelay.TextOf(res)
		}
		out = append(out, c)
		time.Sleep(loadEvery)
	}
	return out
}

// judged reports the calls and fails on an answer past 30 s or a cancellation called Safari's.
func judged(name string, calls []loadCall) error {
	var slow, failed int
	var worst time.Duration
	for _, c := range calls {
		worst = max(worst, c.took)
		if c.took > 5*time.Second {
			slow++
		}
		if c.isErr {
			failed++
			step("%s: %s answered an error in %s: %q", name, c.what, c.took.Round(100*time.Millisecond), short(c.text))
		}
	}
	step("%s: %d calls, %d over 5 s, %d errors, the slowest %s", name, len(calls), slow, failed, worst.Round(100*time.Millisecond))
	for _, c := range calls {
		switch {
		case c.took >= 30*time.Second:
			return fmt.Errorf("%s answered in %s, past the relay's 30 s (Constitution II)", c.what, c.took.Round(time.Second))
		case strings.Contains(c.text, "CancellationError") || strings.Contains(c.text, "reported a problem: Latchkey"):
			return fmt.Errorf("%s: a stop of Latchkey's was called Safari's problem: %q", c.what, short(c.text))
		}
	}
	return nil
}

// printSteps prints Latchkey's browser and permissions lines since the check began: the steps of
// each slow or cut-off call (FR-492) and the Automation checks that took long.
func (s *sandbox) printSteps(name string) {
	for _, cat := range []string{"browser", "permissions"} {
		log, err := s.m.text("latchkey_log", map[string]any{"category": cat, "lines": 200})
		if err != nil {
			step("%s: Latchkey's %s log couldn't be read: %v", name, cat, err)
			continue
		}
		for line := range strings.SplitSeq(log, "\n") {
			if strings.Contains(line, "Steps:") || strings.Contains(line, "Automation check") {
				fmt.Printf("    %s\n", line)
			}
		}
	}
}

// safariClaudesTabWhileBrowsing: Claude's page moved into a Safari tab of Claude's (sign_in_again)
// is read and clicked in every few seconds for 90 s while the copy's "owner" browses in Safari's
// front tab: pages loading one after another, one of them busy with its own script.
func (s *sandbox) safariClaudesTabWhileBrowsing() error {
	p, err := startWebPages(s.ctx, s.m.marker)
	if err != nil {
		return err
	}
	defer p.close()
	defer closeSafariTabs(p)
	if err := runQuiet("/usr/bin/open", "-g", "-a", "Safari", p.site()+"/owner"); err != nil {
		return err
	}
	t, err := s.ask("browser_look", map[string]any{"url": p.site() + "/"}, "Actions marker "+s.m.marker)
	if err != nil {
		return err
	}
	pg := pageName(t)
	if pg == "" {
		return fmt.Errorf("browser_look url gave the page no name: %q", short(t))
	}
	if _, err := s.ask("browser_look", map[string]any{"page": pg, "sign_in_again": true}, "Safari tab of Claude's"); err != nil {
		return fmt.Errorf("sign_in_again didn't move the page into Safari: %w", err)
	}
	// The owner browses in the front tab: a page every 2 s, every fourth one busy for 20 s.
	stop := make(chan struct{})
	var wg sync.WaitGroup
	wg.Go(func() {
		pages := []string{"/owner", "/next", "/long", "/busy"}
		for i := 0; ; i++ {
			select {
			case <-stop:
				return
			case <-time.After(2 * time.Second):
			}
			_ = osa(`on run argv
tell application "Safari"
activate
set URL of current tab of front window to (item 1 of argv)
end tell
end run`, p.site()+pages[i%len(pages)])
		}
	})
	reads := s.timedCalls("browser_look page", "browser_look", map[string]any{"page": pg})
	clicks := s.timedCalls("browser_act click", "browser_act", map[string]any{"page": pg, "action": "scroll", "direction": "down"})
	close(stop)
	wg.Wait()
	s.printSteps("safari-claudes-tab-while-browsing")
	if err := judged("safari-claudes-tab-while-browsing", append(reads, clicks...)); err != nil {
		return err
	}
	if _, err := s.m.call("browser_act", map[string]any{"page": pg, "action": "close"}); err != nil {
		return fmt.Errorf("closing Claude's tab: %w", err)
	}
	return nil
}

// safariRelaunch: Safari quit and opened again, then the tabs listed and an owner's tab read every
// 3 s for 90 s (its scripting wedged within a minute of a relaunch on 2026-11-28).
func (s *sandbox) safariRelaunch() error {
	p, err := startWebPages(s.ctx, s.m.marker)
	if err != nil {
		return err
	}
	defer p.close()
	defer closeSafariTabs(p)
	_ = osa(`tell application "Safari" to quit`)
	if !waitFor(20*time.Second, func() bool {
		n, err := osaOut(`tell application "System Events" to return (count of (processes whose bundle identifier is "com.apple.Safari")) as text`)
		return err == nil && n == "0"
	}) {
		return errors.New("the Safari app didn't quit")
	}
	if err := runQuiet("/usr/bin/open", "-g", "-a", "Safari", p.site()+"/owner"); err != nil {
		return err
	}
	var ref string
	if !waitFor(30*time.Second, func() bool {
		t, err := s.m.text("browser_look", map[string]any{"tabs": true})
		if err != nil {
			return false
		}
		for line := range strings.SplitSeq(t, "\n") {
			if strings.Contains(line, "/owner") || strings.Contains(line, "Owner page") {
				ref = tabRefRE.FindString(line)
			}
		}
		return ref != ""
	}) {
		return errors.New("after the relaunch, the owner's tab isn't in the tab list")
	}
	lists := s.timedCalls("browser_look tabs", "browser_look", map[string]any{"tabs": true})
	reads := s.timedCalls("browser_look tab", "browser_look", map[string]any{"tab": ref})
	s.printSteps("safari-relaunch")
	return judged("safari-relaunch", append(lists, reads...))
}
