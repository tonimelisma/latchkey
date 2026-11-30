package main

import (
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/tonimelisma/latchkey/relay/internal/e2erelay"
)

// safariOwnerTabTimes: how long an action in one of the owner's Safari tabs takes (issue #17;
// spec 005 FR-492): the owner's tab, opened in the background, read, clicked and scrolled
// ownerTabRounds times each, every answer timed. It prints each kind's median and slowest, and
// the steps of every call over 5 s, and fails only past the relay's 30 s or when a click didn't
// reach the page.
func (s *sandbox) safariOwnerTabTimes() error {
	p, err := startWebPages(s.ctx, s.m.marker)
	if err != nil {
		return err
	}
	defer p.close()
	defer closeSafariTabs(p)
	if err := runQuiet("/usr/bin/open", "-g", "-a", "Safari", p.site()+"/tap"); err != nil {
		return err
	}
	var ref string
	if !waitFor(30*time.Second, func() bool {
		t, err := s.m.text("browser_look", map[string]any{"tabs": true})
		if err != nil {
			return false
		}
		for line := range strings.SplitSeq(t, "\n") {
			if strings.Contains(line, "Tap page") || strings.Contains(line, "/tap") {
				ref = tabRefRE.FindString(line)
			}
		}
		return ref != ""
	}) {
		return errors.New("the owner's Safari tab isn't in the tab list")
	}
	tab := map[string]any{"tab": ref}
	t, err := s.look(tab, nil, "Tap page marker "+s.m.marker)
	if err != nil {
		return fmt.Errorf("reading the owner's tab: %w", err)
	}
	button := refFor(t, "Tap once")
	if button == "" {
		return fmt.Errorf("the tap page lists no Tap once button: %q", short(t))
	}
	kinds := []struct {
		what, tool string
		args       map[string]any
	}{
		{"read", "browser_look", map[string]any{"tab": ref}},
		{"click", "browser_act", map[string]any{"tab": ref, "action": "click", "ref": button}},
		{"scroll", "browser_act", map[string]any{"tab": ref, "action": "scroll", "direction": "down"}},
	}
	var all []loadCall
	for _, k := range kinds {
		var took []time.Duration
		for range ownerTabRounds {
			start := time.Now()
			res, err := s.m.call(k.tool, k.args)
			c := loadCall{what: "owner tab " + k.what, took: time.Since(start)}
			if err != nil {
				c.isErr, c.text = true, err.Error()
			} else {
				c.isErr, c.text = res.IsError, e2erelay.TextOf(res)
			}
			all = append(all, c)
			took = append(took, c.took)
		}
		slices.Sort(took)
		step("safari-owner-tab-times: %s ×%d: median %s, slowest %s", k.what, len(took),
			took[len(took)/2].Round(10*time.Millisecond), took[len(took)-1].Round(10*time.Millisecond))
	}
	s.printSteps("safari-owner-tab-times")
	if err := judged("safari-owner-tab-times", all); err != nil {
		return err
	}
	if _, err := s.look(tab, nil, fmt.Sprintf("taps %d", ownerTabRounds)); err != nil {
		return fmt.Errorf("the clicks didn't all reach the page: %w", err)
	}
	if _, err := s.m.call("browser_act", map[string]any{"tab": ref, "action": "close"}); err != nil {
		return fmt.Errorf("closing the owner's tab: %w", err)
	}
	return nil
}

// ownerTabRounds is how many times safari-owner-tab-times does each action.
const ownerTabRounds = 5
