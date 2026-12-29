package browser

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/chromedp/cdproto/cdp"
	cdppage "github.com/chromedp/cdproto/page"
	"github.com/chromedp/chromedp"

	"github.com/tonimelisma/latchkey/linux/internal/logins"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

const (
	noLogins = "This browser holds no sign-ins yet. They come by themselves from the Latchkey app on the owner's Mac, when both are online and the app holds them (its menu: Export Passwords to Latchkey…)."
	// clearWithin bounds emptying a field after its call has run out of time.
	clearWithin = 3 * time.Second
	// readWithin is the most a page gets to read what was typed, and answerIn what of the call's time is left after it.
	readWithin = 15 * time.Second
	answerIn   = 3 * time.Second
)

// loginTools are logins_find and logins_fill, named and used like the Mac's.
func (b *Browser) loginTools() []tools.Tool {
	return []tools.Tool{
		{
			Def: tools.Make(tools.Spec{
				Name: "logins_find", Title: "Find Saved Sign-ins",
				Description: "Lists the sites this browser can sign in to with the owner's saved passwords: each site, the user name, and whether there is also a verification code. " +
					"Never shows a password or a code. With site: only sign-ins for that site. To type one into a page, use logins_fill.",
				Input:    map[string]any{"site": tools.String("Only sign-ins for this site, like github.com")},
				ReadOnly: true,
			}),
			Run: b.findLogins,
		},
		{
			Def: tools.Make(tools.Spec{
				Name: "logins_fill", Title: "Type a Saved Sign-in",
				Description: "Types the owner's saved user name, password, or a verification code into a field of one of your own pages (opened with browser_look), then presses the button you name. " +
					"No answer shows the password or a saved code. You do the signing in: read the page, name the field by its reference from browser_look (field, like e18), " +
					"say what to type (fill: user, password, or code) and, for a password or a code, the button to press right after (press, like e21: Sign On, Continue). " +
					"Latchkey types it, presses that button, empties what it typed, and answers with the page as it is; read the page after each fill and judge for yourself whether you are signed in, " +
					"asked for a code, refused, or stopped by a check. It never presses anything else: press buttons like \"Text me\" yourself with browser_act. " +
					"A code: the sign-in's own code generator is used when it has one; for a code the site texted or emailed, get it yourself and pass it as code. " +
					"user: which user name, when there are several (logins_find lists them).",
				Input: map[string]any{
					"page":   tools.String("The page, by the name browser_look gave, like p4k2"),
					"field":  tools.String("The field to type into, by its reference from browser_look, like e18 (or f1e3 in a frame)"),
					"fill":   tools.Enum([]string{"user", "password", "code"}, "What to type: the saved user name, password, or a code"),
					"press":  tools.String("The button to press right after, like e21 (needed with password and code)"),
					"user":   tools.String("Which saved user name, when there are several"),
					"number": tools.Integer("Which sign-in, when logins_find lists several with the same user name: the number it gives"),
					"code":   tools.String("For fill code: a code the site texted or emailed (else the one from the saved code generator)"),
				},
				Required: []string{"field", "fill"}, OpenWorld: true, DeadlineMS: deadlineMS,
			}),
			Run: b.fillLogin,
		},
	}
}

func (b *Browser) findLogins(_ context.Context, args tools.Args) tools.Result {
	wanted, err := args.String("site")
	if err != nil {
		return tools.Failf("%v.", err)
	}
	held, err := b.opts.Logins.Load()
	if err != nil {
		return tools.Failf("The sign-ins can't be read: %v.", err)
	}
	if held == nil || len(held.Logins) == 0 {
		return tools.Text(noLogins)
	}
	key := logins.Site(wanted)
	var shown []agentproto.Login
	codes, sites, all := 0, map[string]bool{}, distinct(held.Logins)
	for _, l := range all {
		if strings.TrimSpace(wanted) != "" && !strings.Contains(l.Site, key) && !strings.HasSuffix(key, "."+l.Site) {
			continue
		}
		shown = append(shown, l)
		sites[l.Site] = true
		if l.OTP != "" {
			codes++
		}
	}
	when := held.At.UTC().Format("2 Jan 2006 15:04 UTC")
	if len(shown) == 0 {
		return tools.Text(fmt.Sprintf("No saved sign-in for %s. There are %d for other sites (handed over on the Mac %s).", wanted, len(all), when))
	}
	slices.SortStableFunc(shown, func(a, b agentproto.Login) int {
		return cmp.Or(strings.Compare(a.Site, b.Site), strings.Compare(strings.ToLower(a.User), strings.ToLower(b.User)))
	})
	out := &strings.Builder{}
	fmt.Fprintf(out, "Saved sign-ins (handed over on the Mac %s); type one into a page with logins_fill.\n%d for %d sites; %d with a verification code, marked below.\n", when, len(shown), len(sites), codes)
	left := 0
	for _, l := range shown {
		line := "- " + l.Site + " — " + userName(l)
		if same := twins(all, l); len(same) > 1 {
			line += fmt.Sprintf(" (number %d of %d with this user name: %q)", slices.Index(same, l)+1, len(same), oneLine(l.Title, 100))
		}
		if l.OTP != "" {
			line += " (has a verification code)"
		}
		if out.Len()+len(line) > resultSize-200 {
			left++
			continue
		}
		out.WriteString(line + "\n")
	}
	if left > 0 {
		fmt.Fprintf(out, "%d more didn't fit: pass site to narrow the list.", left)
	}
	return tools.Text(out.String())
}

func userName(l agentproto.Login) string {
	if l.User == "" {
		return "(no user name)"
	}
	return oneLine(l.User, 200)
}

// distinct leaves out a sign-in that is the same as an earlier one but for its title.
func distinct(list []agentproto.Login) []agentproto.Login {
	var out []agentproto.Login
	seen := map[agentproto.Login]bool{}
	for _, l := range list {
		key := l
		key.Title, key.User = "", strings.ToLower(l.User)
		if !seen[key] {
			seen[key] = true
			out = append(out, l)
		}
	}
	return out
}

// twins are the sign-ins with the site and user name of l, itself included. Their order numbers them for Claude.
func twins(list []agentproto.Login, l agentproto.Login) []agentproto.Login {
	var out []agentproto.Login
	for _, x := range list {
		if x.Site == l.Site && strings.EqualFold(x.User, l.User) {
			out = append(out, x)
		}
	}
	return out
}

func userNames(list []agentproto.Login) string {
	var out []string
	for _, l := range list {
		out = append(out, userName(l))
	}
	return strings.Join(out, ", ")
}

// fillAsk is what Claude asked logins_fill for.
type fillAsk struct {
	field, kind, press, user, code string
	number                         int // which of several with the same user name; 0: not said
}

var codeForm = regexp.MustCompile(`^[A-Za-z0-9-]{4,10}$`)

func (b *Browser) fillLogin(ctx context.Context, args tools.Args) tools.Result {
	ctx, cancel := context.WithTimeout(ctx, b.limit-clearWithin) // emptying the field may come after it
	defer cancel()
	name, err1 := args.String("page")
	field, err2 := args.String("field")
	kind, err3 := args.String("fill")
	press, err4 := args.String("press")
	user, err5 := args.String("user")
	code, err6 := args.String("code")
	number, err7 := args.Int("number", 0, 1, 1000)
	if err := errors.Join(err1, err2, err3, err4, err5, err6, err7); err != nil {
		return tools.Failf("%v.", err)
	}
	ask := fillAsk{strings.TrimSpace(field), kind, strings.TrimSpace(press), strings.TrimSpace(user), strings.TrimSpace(code), number}
	switch {
	case ask.field == "":
		return tools.Failf("Name the field to type into with field, like e18.")
	case !slices.Contains([]string{"user", "password", "code"}, kind):
		return tools.Failf("fill must be user, password, or code, not %q.", kind)
	case kind != "user" && ask.press == "":
		return tools.Failf("With %s, name the button to press right after with press (like Sign On or Continue): a %s never stays typed in the page.", kind, kind)
	case ask.code != "" && kind != "code":
		return tools.Failf("code goes with fill code.")
	case ask.code != "" && !codeForm.MatchString(ask.code):
		return tools.Failf("code must be the verification code alone: 4 to 10 letters or digits.")
	}
	held, err := b.opts.Logins.Load()
	if err != nil {
		return tools.Failf("The sign-ins can't be read: %v.", err)
	}
	if held == nil || len(held.Logins) == 0 {
		return tools.Failf("%s", noLogins)
	}
	p, err := b.page(name)
	if err != nil {
		return b.problem(nil, err)
	}
	if err := p.enter(ctx); err != nil {
		return b.problem(p, err)
	}
	defer p.leave()
	defer p.emptyLater()
	p.sent(nil)
	p.inAdvance(nil)
	defer p.advanceEnds()
	p.record.acts()
	said := make(chan string, 1)
	err = p.do(ctx, func(ctx context.Context) error {
		s, err := b.typeSaved(ctx, p, held.Logins, ask)
		said <- s
		return err
	})
	var no refusal
	switch {
	case errors.Is(err, errAsked):
		return b.show(ctx, p, "The page asked something while Latchkey typed the "+kind+" or pressed the button, which stopped there.", "", 0, false)
	case errors.As(err, &no):
		r := b.show(ctx, p, string(no), "", 0, false)
		r.IsError = true
		return r
	case err != nil:
		return b.problem(p, err)
	}
	return b.show(ctx, p, <-said, "", 0, false)
}

// refusal is why nothing was typed or pressed, shown with the page as it is.
type refusal string

func (r refusal) Error() string { return string(r) }

func refuse(format string, args ...any) error { return refusal(fmt.Sprintf(format, args...)) }

// typeSaved types one of the owner's sign-ins into the field and presses the button. Where it may go
// is decided from Chromium's own record of the frames' addresses, and again in the page's document
// as each character goes in.
func (b *Browser) typeSaved(ctx context.Context, p *webPage, all []agentproto.Login, ask fillAsk) (string, error) {
	f, inner, spot, err := p.at(ctx, ask.field)
	if err != nil {
		return "", err
	}
	chain, err := f.addresses(ctx)
	if err != nil {
		return "", err
	}
	here, page := chain[0], chain[len(chain)-1]
	login, err := choose(all, here, ask)
	if err != nil {
		return "", err
	}
	for _, a := range chain {
		if !logins.Fills(login.Site, a) {
			return "", refuse("%s is in a frame inside a page of %s, which isn't %s's own https page, so nothing was typed: a sign-in goes only into its own site's pages and frames.", ask.field, hostOf(page), login.Site)
		}
	}
	if spot.Over != "" {
		return "", refuse("%s is under another element on the page, so a person couldn't reach it: nothing was typed. Close what covers it first.", ask.field)
	}
	value, what, usedAt, err := b.value(login, ask)
	if err != nil {
		return "", err
	}
	if ask.press != "" { // there before anything is typed
		pf, pressInner, err := p.find(ctx, ask.press)
		if err != nil {
			return "", err
		}
		for _, e := range []struct {
			f          *frame
			ref, inner string
		}{{pf, ask.press, pressInner}, {f, ask.field, inner}} { // a button outside the form can send it too
			var to struct{ Found, Safe bool }
			if err := e.f.call(ctx, &to, "sends", e.inner); err != nil {
				return "", err
			}
			if !to.Found {
				return "", refuse("There's no %s on the page, so nothing was typed.", e.ref)
			}
			if !to.Safe {
				return "", refuse("The form of %s goes to a plain http address, so nothing was typed: sign-ins go only over https.", e.ref)
			}
		}
	}
	if ask.kind != "user" {
		var life time.Duration
		if ask.kind == "code" {
			life = codeHidden
		}
		b.hidden.add(value, life)
		p.mayHold(f)
	}
	// The mouse first, as a person does; the script then takes the focus itself.
	if spot.Shown {
		if err := p.press(ctx, spot, 0, nil); err != nil {
			return "", err
		}
	}
	u, err := url.Parse(here)
	if err != nil {
		return "", err
	}
	var done struct {
		Step  string `json:"step"`
		Is    string `json:"is"`
		Boxes int    `json:"boxes"`
	}
	if err := f.call(ctx, &done, "fillSaved", inner, ask.kind, value, strings.ToLower(u.Hostname())); err != nil {
		return "", err
	}
	switch done.Step {
	case "filled":
	case "missing":
		return "", refuse("%s is gone from the page, so nothing was typed.", ask.field)
	case "wrongsite":
		return "", refuse("The page went to another site before anything was typed, so nothing was typed.")
	case "notfield":
		wanted := map[string]string{"user": "a text or email field", "password": "a password field", "code": "a code field or box"}[ask.kind]
		return "", refuse("%s isn't %s (it is a %s field), so nothing was typed or pressed.", ask.field, wanted, done.Is)
	default:
		return "", refuse("%s didn't hold what Latchkey typed (the page changed it), so nothing was pressed.", ask.field)
	}
	if !usedAt.IsZero() {
		b.opts.Logins.UsedCode(login, usedAt)
	}
	said := fmt.Sprintf("Typed %s for %s", what, login.Site)
	if ask.number > 0 {
		said += fmt.Sprintf(" (number %d: %q)", ask.number, oneLine(login.Title, 100))
	}
	said += " into " + ask.field
	if done.Boxes > 1 {
		said += fmt.Sprintf(" (%d boxes)", done.Boxes)
	}
	if ask.press == "" {
		return said + ".", nil
	}
	_, err = p.click(ctx, ask.press, 0)
	if errors.Is(err, errGone) {
		// Some pages go on by themselves once the last character is in.
		return said + "; " + ask.press + " was no longer on the page then, so nothing was pressed.", nil
	}
	if err != nil {
		return "", refuse("%s, but %s couldn't be pressed: %v.", said, ask.press, err)
	}
	if ask.kind != "user" {
		if pf, pressInner, err := p.find(ctx, ask.press); err == nil {
			p.sent(&sender{ref: ask.press, inner: pressInner, button: pf, field: f})
		}
	}
	return said + ", then pressed " + ask.press + ".", nil
}

// sender is the button that sends a password or code, and the frame with the field.
type sender struct {
	ref, inner    string
	button, field *frame
}

// sent notes the button that was pressed to send what was typed, and answers with the one before.
func (p *webPage) sent(s *sender) *sender {
	p.mu.Lock()
	defer p.mu.Unlock()
	was := p.sender
	p.sender = s
	return was
}

// letRead waits while the page keeps the button turned off and the field still holds what was typed: a page may do
// something else first, and read the field only then (fixtures/issues/password-read-after-the-press).
func (p *webPage) letRead(ctx context.Context) (waited bool) {
	s := p.sent(nil)
	if s == nil {
		return false
	}
	end := time.Now().Add(readWithin)
	if d, ok := ctx.Deadline(); ok && d.Add(-answerIn).Before(end) {
		end = d.Add(-answerIn)
	}
	limit, cancel := context.WithDeadline(ctx, end)
	defer cancel()
	began := time.Now()
	for limit.Err() == nil {
		var button, field struct{ Off, Held bool }
		// A page that went on, or is on its way, has neither any more.
		if p.onItsWay() != "" || s.button.call(limit, &button, "working", s.inner) != nil || s.field.call(limit, &field, "working", "") != nil {
			break
		}
		if !button.Off || !field.Held {
			return waited
		}
		waited = true
		select {
		case <-limit.Done():
		case <-time.After(100 * time.Millisecond):
		}
	}
	// By the clock: the last question to the page has a timer of its own for the same moment, which can end first.
	if waited && !time.Now().Before(end) && ctx.Err() == nil {
		p.mu.Lock()
		p.told = append(p.told, fmt.Sprintf("%s was still turned off %d s later, as while a page works, and what Latchkey typed was emptied then: a page that reads it only after that finds nothing.", s.ref, int(time.Since(began).Seconds())))
		p.mu.Unlock()
	}
	return waited
}

// choose finds the sign-in for the address the field is on: the one saved for that very host first,
// then one for a site it is under, then one elsewhere on the same registered site.
func choose(all []agentproto.Login, address string, ask fillAsk) (agentproto.Login, error) {
	host := hostOf(address)
	if u, err := url.Parse(address); err == nil {
		host = strings.ToLower(u.Hostname())
		if u.Scheme != "https" {
			return agentproto.Login{}, refuse("Sign-ins are typed only on https pages; this is %s.", oneLine(address, 200))
		}
	}
	var fits []agentproto.Login
	for _, l := range distinct(all) {
		if logins.Fills(l.Site, address) {
			fits = append(fits, l)
		}
	}
	if len(fits) == 0 {
		return agentproto.Login{}, refuse("There is no saved sign-in for %s (logins_find lists them all).", host)
	}
	near := func(l agentproto.Login) int {
		switch {
		case l.Site == host:
			return 0
		case strings.HasSuffix(host, "."+l.Site):
			return 1
		}
		return 2
	}
	slices.SortStableFunc(fits, func(a, b agentproto.Login) int { return near(a) - near(b) })
	if ask.user != "" {
		names := userNames(fits)
		fits = slices.DeleteFunc(fits, func(l agentproto.Login) bool { return !strings.EqualFold(l.User, ask.user) })
		if len(fits) == 0 {
			return agentproto.Login{}, refuse("%s has no saved sign-in for %s. Its user names: %s.", host, ask.user, names)
		}
	}
	for _, l := range fits[1:] {
		if ask.code == "" && !strings.EqualFold(l.User, fits[0].User) {
			return agentproto.Login{}, refuse("%s has several saved sign-ins: %s. Call again with user.", host, userNames(fits))
		}
	}
	same := twins(fits, fits[0])
	switch {
	case ask.number > len(same):
		return agentproto.Login{}, refuse("%s has %d saved sign-ins for %s, so there is no number %d.", fits[0].Site, len(same), userName(fits[0]), ask.number)
	case ask.number > 0:
		return same[ask.number-1], nil
	case len(same) > 1 && ask.kind != "user" && ask.code == "":
		var titles []string
		for i, l := range same {
			titles = append(titles, fmt.Sprintf("%d (%q)", i+1, oneLine(l.Title, 100)))
		}
		return agentproto.Login{}, refuse("%s has %d different saved sign-ins for %s: %s. Nothing was typed. Call again with number.", fits[0].Site, len(same), userName(fits[0]), strings.Join(titles, ", "))
	}
	return fits[0], nil
}

// value is what to type, and in words. usedAt is set for a code from the generator, which counts as
// used only once it is typed.
func (b *Browser) value(l agentproto.Login, ask fillAsk) (value, what string, usedAt time.Time, err error) {
	switch {
	case ask.kind == "user" && l.User == "":
		return "", "", usedAt, refuse("The saved sign-in for %s has no user name.", l.Site)
	case ask.kind == "user":
		return l.User, "the saved user name (" + userName(l) + ")", usedAt, nil
	case ask.kind == "password" && l.Password == "":
		return "", "", usedAt, refuse("The saved sign-in for %s has no password.", l.Site)
	case ask.kind == "password":
		return l.Password, "the saved password (" + userName(l) + ")", usedAt, nil
	case ask.code != "":
		return ask.code, "the code you passed", usedAt, nil
	}
	now := time.Now()
	code, next, err := b.opts.Logins.Code(l, now)
	if errors.Is(err, logins.ErrNoGenerator) {
		return "", "", usedAt, refuse("There is no saved code generator for %s, so nothing was typed. Get the code the site sent and call again with code.", l.Site)
	}
	if err != nil {
		return "", "", usedAt, err
	}
	if code == "" {
		return "", "", usedAt, refuse("This saved code was already typed; the next one comes in %d seconds: call again then.", int(next.Seconds())+1)
	}
	return code, "the saved code (" + userName(l) + ")", now, nil
}

// addresses are those of the frame and of every frame around it, the page's last, as Chromium has
// them: a page's script can't make itself another site.
func (f *frame) addresses(ctx context.Context) ([]string, error) {
	var out []string
	at, root := f.id, f
	for {
		if root.embeds == "" && root.parent != nil {
			root = root.parent // a frame in its page's process: the target's first frame has the tree
		}
		c, cancel := within(root.session, ctx)
		tree, err := chromedp.Call(c, cdppage.GetFrameTree, cdp.Empty{})
		cancel()
		if err != nil {
			return nil, err
		}
		path := pathTo(tree.FrameTree, at)
		if path == nil {
			return nil, errGoneFrame
		}
		out = append(out, path...)
		if root.parent == nil {
			return out, nil
		}
		at, root = root.embeds, root.parent
	}
}

var errGoneFrame = fmt.Errorf("the field's frame %w", errGone)

// pathTo are the addresses from a frame up to the first of its tree.
func pathTo(t *cdppage.FrameTree, id cdp.FrameID) []string {
	if t == nil || t.Frame == nil {
		return nil
	}
	if t.Frame.ID == id {
		return []string{t.Frame.URL}
	}
	for _, child := range t.ChildFrames {
		if p := pathTo(child, id); p != nil {
			return append(p, t.Frame.URL)
		}
	}
	return nil
}

// mayHold notes a frame a password or code goes into, until it is emptied again.
func (p *webPage) mayHold(f *frame) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.typedIn = append(p.typedIn, f)
}

// emptyTyped empties what Latchkey typed. A frame that is gone, or shows another document, holds
// nothing of it any more.
func (p *webPage) emptyTyped(ctx context.Context) error {
	p.mu.Lock()
	frames := p.typedIn
	p.typedIn = nil
	p.mu.Unlock()
	var failed error
	for _, f := range frames {
		var ok bool
		if err := f.call(ctx, &ok, "emptySaved"); err != nil && f.there(ctx) {
			failed = err
			p.mayHold(f)
		}
	}
	return failed
}

// there reports whether the frame is still in the page.
func (f *frame) there(ctx context.Context) bool {
	_, err := f.addresses(ctx)
	return err == nil || (!errors.Is(err, errGone) && f.session.Err() == nil)
}

// emptyLater empties what a call that ran out of time left typed.
func (p *webPage) emptyLater() {
	p.sent(nil)
	p.mu.Lock()
	left := len(p.typedIn) > 0 && p.dialog == nil // a page with a dialog answers nothing; the next call empties it
	p.mu.Unlock()
	if !left {
		return
	}
	ctx, cancel := context.WithTimeout(p.ctx, clearWithin)
	defer cancel()
	_ = p.emptyTyped(ctx)
}
