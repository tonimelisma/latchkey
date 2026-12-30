// Package browser is the Browser capability on Linux (docs/requirements/linux-browser.md): Chromium
// with no screen, driven through a pipe, with pages of Claude's own. It opens none of the server's
// files as pages, since the owner's sign-ins live beside it; it gives pages files, and saves theirs, as far as Files
// is allowed on the server. Claude's scripts run in its pages and reach what the page holds, a typed password
// included; answers have what Latchkey typed blanked out (ADR 0265).
package browser

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/chromedp/cdproto/target"
	"github.com/chromedp/cdproto/webauthn"
	"github.com/chromedp/chromedp"

	"github.com/tonimelisma/latchkey/linux/internal/files"
	"github.com/tonimelisma/latchkey/linux/internal/logins"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

const (
	// maxPages is the most pages open at once, as on the Mac.
	maxPages = 10
	// idleBeforeReplaced is how long a page goes unused before a new one may take its place.
	idleBeforeReplaced = 10 * time.Minute
	// dialogWait is how long a page's question waits for Claude before it gets Cancel.
	dialogWait = 5 * time.Minute
)

// Options say which Chromium runs and where it keeps its profile.
type Options struct {
	Exec      string // Chromium's program; empty: the first of Installed that starts
	Profile   string // the profile folder: cookies and signed-in sessions stay here
	Logger    *slog.Logger
	Logins    *logins.Store // the owner's sign-ins; nil: the browser types none
	Files     *files.Files  // says which files a page may get; nil: none, and none is saved
	Downloads string        // where pages' files go
	Saving    string        // where they are while they arrive: a folder of Latchkey's own
	// Flags are more switches for Chromium (tests).
	Flags []chromedp.ExecAllocatorOption
}

// Browser is one Chromium and Claude's pages in it. It starts with the first page and starts again
// after a crash.
type Browser struct {
	opts  Options
	limit time.Duration // the most a call takes

	starting sync.Mutex // one start or stop at a time

	mu    sync.Mutex
	root  context.Context
	link  *link         // between Chromium and chromedp; nil: it couldn't be made
	pid   int           // Chromium's process
	exit  chan struct{} // closed when a Chromium that was taken over has ended; nil for one started here
	ran   build         // the program that runs
	first target.ID     // the empty tab Chromium starts with
	pages map[string]*webPage
	// closed are pages that are gone, for problem reports.
	closed []closedPage
	saved  []byte           // the session cookies as last written
	saves  map[string]*save // files arriving from pages, by Chromium's name for each
	// openers is which tab opened each tab, by id: one opened for a file is gone before its file arrives.
	openers map[target.ID]target.ID
	windows map[target.ID]*webPage        // tabs that pages opened and that weren't taken over yet
	line    target.SessionID              // the line's connection (windows.go)
	handed  *link                         // Chromium's, once it was handed over
	guards  map[target.SessionID]*webPage // whose guard each is, by its connection (windows.go)

	filesLevel string   // what Files allows on this server
	identity   identity // the compatibility identity this Chromium was launched with

	visits visits // when each site last gave a page

	hidden hidden // what was typed for Claude and is blanked out of every answer
}

// New makes a browser; nothing runs until the first page.
func New(o Options) *Browser {
	if o.Logger == nil {
		o.Logger = slog.New(slog.DiscardHandler)
	}
	return &Browser{opts: o, limit: answerWithin, pages: map[string]*webPage{}, saves: map[string]*save{}}
}

// flags are Chromium's switches. The sandbox stays on: chromedp turns it off for root unless told
// otherwise, and Chromium then refuses to start, which is what should happen.
func (b *Browser) flags(program string, id identity) []chromedp.ExecAllocatorOption {
	o := []chromedp.ExecAllocatorOption{
		chromedp.NoFirstRun, chromedp.NoDefaultBrowserCheck,
		chromedp.Flag("headless", "new"),
		chromedp.Flag("no-sandbox", false),
		// Chrome treats its debugging pipe as automation and reports navigator.webdriver true.
		// We need the pipe (no TCP port), so keep that runtime feature off instead of patching the page.
		chromedp.Flag("disable-blink-features", "AutomationControlled"),
		chromedp.Flag("disable-sync", true),
		chromedp.Flag("disable-breakpad", true),
		chromedp.Flag("password-store", "basic"),
		chromedp.ExecPath(program),
		chromedp.UserDataDir(b.opts.Profile),
		chromedp.WindowSize(windowWidth, windowHeight),
		chromedp.StartTimeout(20 * time.Second),
		chromedp.ModifyCmdFunc(linked(b.opts.Logger, func(l *link) {
			b.mu.Lock()
			b.link = l
			b.mu.Unlock()
		})),
	}
	if id.userAgent != "" {
		o = append(o, chromedp.Flag("user-agent", id.userAgent))
	}
	if info := id.screenInfoArg(); info != "" {
		o = append(o, chromedp.Flag("screen-info", info))
	}
	return append(o, b.opts.Flags...)
}

// outdated reports whether the system has updated or removed the program since it started and nobody uses a
// page: the one that runs then lacks the update's security fixes.
func (b *Browser) outdated() bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.ran == buildOf(b.ran.path) {
		return false
	}
	for _, p := range b.pages {
		if time.Since(p.lastUsed()) < idleBeforeReplaced {
			return false
		}
	}
	return true
}

// running gives Chromium's context, starting it when it isn't running, or when a newer one is installed.
// It doesn't start one for a call that has ended: the browser may have been turned off since.
func (b *Browser) running(ctx context.Context) (context.Context, error) {
	b.starting.Lock()
	defer b.starting.Unlock()
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	b.mu.Lock()
	root := b.root
	b.mu.Unlock()
	installed, err := []string{b.opts.Exec}, error(nil)
	if b.opts.Exec == "" {
		installed, err = Installed()
	}
	if root != nil && root.Err() == nil {
		if err != nil || !b.outdated() {
			return root, nil
		}
		b.opts.Logger.Info("Chromium was updated; starting the new one")
		b.stop()
	}
	if err != nil {
		return nil, err
	}
	if err := os.MkdirAll(b.opts.Profile, 0o700); err != nil {
		return nil, err
	}
	var failed error
	for _, program := range installed {
		if err := ctx.Err(); err != nil { // the one before took all the time
			return nil, errors.Join(failed, err)
		}
		root, err := b.launch(program)
		if err == nil {
			return root, nil
		}
		b.opts.Logger.Warn("Chromium didn't start", "program", program, "err", err)
		failed = errors.Join(failed, err)
	}
	return nil, failed
}

// launch starts the browser at program. The caller holds starting.
func (b *Browser) launch(program string) (context.Context, error) {
	// Only Latchkey uses this profile. Chromium's lock names the computer it ran on, so one left by a
	// killed Chromium would keep it from starting once the server has another name.
	for _, f := range []string{"SingletonLock", "SingletonCookie", "SingletonSocket"} {
		_ = os.Remove(filepath.Join(b.opts.Profile, f))
	}
	start, ran := time.Now(), buildOf(program)
	id := identify(program)
	alloc, _ := chromedp.NewExecAllocator(context.Background(), b.flags(program, id)...) //nolint:govet // it ends with the browser's own context, in Close
	root, cancel := chromedp.NewContext(alloc)
	err := chromedp.Do(root)
	if err == nil {
		b.mu.Lock() // before Chromium tells of the first
		b.saves, b.openers = map[string]*save{}, map[target.ID]target.ID{}
		b.windows, b.guards = map[target.ID]*webPage{}, map[target.SessionID]*webPage{}
		b.mu.Unlock()
		err = b.takeSaves(root)
	}
	if err != nil {
		cancel()
		return nil, fmt.Errorf("%s: Chromium didn't start: %w", program, err)
	}
	b.mu.Lock()
	b.lose()
	b.root, b.ran, b.first, b.pages = root, ran, chromedp.FromContext(root).Target.TargetID, map[string]*webPage{}
	b.identity, b.pid, b.exit = id, chromedp.FromContext(root).Browser.Process().Pid, nil
	b.mu.Unlock()
	b.restoreSessions(root)
	if err := b.openLine(root); err != nil {
		b.opts.Logger.Warn("a window's first question may not be heard", "err", err)
	}
	b.opts.Logger.Info("Chromium started", "program", program, "ms", time.Since(start).Milliseconds())
	go func() {
		<-root.Done()
		b.opts.Logger.Info("Chromium stopped", "ran", time.Since(start).Round(time.Second))
	}()
	return root, nil
}

// Close ends Chromium, letting it write its cookies.
func (b *Browser) Close() {
	b.starting.Lock()
	defer b.starting.Unlock()
	b.stop()
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.handed != nil { // the next version didn't start after all
		b.handed.close()
		b.handed = nil
	}
}

// stop is Close for a caller that holds starting.
func (b *Browser) stop() {
	b.mu.Lock()
	root, l, pid, exit := b.root, b.link, b.pid, b.exit
	b.root = nil
	b.mu.Unlock()
	if root == nil || root.Err() != nil {
		return
	}
	b.keepSessions(root)
	if exit != nil {
		b.quit(l, pid, exit)
		return
	}
	ctx, cancel := context.WithTimeout(root, 8*time.Second)
	defer cancel()
	if err := chromedp.Cancel(ctx); err != nil {
		b.opts.Logger.Warn("Chromium didn't close cleanly", "err", err)
	}
}

// within is a page's context that also ends when ctx does, and says when that is.
func within(page, ctx context.Context) (context.Context, context.CancelFunc) {
	c, cancel := context.WithCancel(tools.WithWrapUp(page, tools.WrapUp(ctx)))
	stop := context.AfterFunc(ctx, cancel)
	end := func() { stop(); cancel() }
	if at, limited := ctx.Deadline(); limited {
		timed, over := context.WithDeadline(c, at)
		return timed, func() { over(); end() }
	}
	return c, end
}

const nameLetters = "abcdefghjkmnpqrstuvwxyz23456789"

// newName is a page's name, like p4k2. The caller holds mu.
func (b *Browser) newName() string {
	for {
		raw := make([]byte, 3)
		_, _ = rand.Read(raw)
		n := "p"
		for _, r := range raw {
			n += string(nameLetters[int(r)%len(nameLetters)])
		}
		if b.pages[n] == nil {
			return n
		}
	}
}

// open makes an empty page, closing the one unused longest when there are maxPages.
func (b *Browser) open(ctx context.Context) (*webPage, error) {
	root, err := b.running(ctx)
	if err != nil {
		return nil, err
	}
	b.mu.Lock()
	var oldest *webPage
	if len(b.pages) >= maxPages {
		for _, p := range b.pages {
			if oldest == nil || p.lastUsed().Before(oldest.lastUsed()) {
				oldest = p
			}
		}
		if time.Since(oldest.lastUsed()) < idleBeforeReplaced {
			b.mu.Unlock()
			return nil, fmt.Errorf("%d pages are open, the most at once, and each was used in the last %d minutes, so no new one was opened. "+
				"Close one of yours with browser_act (action close, page), or open the address in one of yours with browser_look (url and page); don't close another chat's.\n\n%s",
				maxPages, int(idleBeforeReplaced.Minutes()), b.list())
		}
	}
	b.mu.Unlock()
	if oldest != nil {
		b.drop(oldest)
	}
	return b.attach(ctx, root, "", nil)
}

// newPage is a page of a tab, not connected to it yet; without id, connecting makes a new one.
func (b *Browser) newPage(root context.Context, id target.ID, opener *webPage) *webPage {
	p := &webPage{visits: &b.visits, id: id, opener: opener, logger: b.opts.Logger, record: newRecord(), turn: make(chan struct{}, 1), asks: make(chan struct{}, 1), ready: make(chan struct{}), used: time.Now(), numbers: map[string]int{}, frames: map[target.ID]context.Context{}}
	opts := []chromedp.ContextOption{chromedp.WithListener(p.event), chromedp.WithRuntimeDisabled()}
	if id != "" {
		opts = append(opts, chromedp.WithTargetID(id))
	}
	p.ctx, p.cancel = chromedp.NewContext(root, opts...)
	return p
}

// attach makes a page of a tab: a new one, or one a page opened.
func (b *Browser) attach(ctx, root context.Context, id target.ID, opener *webPage) (*webPage, error) {
	b.mu.Lock()
	p := b.windows[id]
	b.mu.Unlock()
	if p == nil {
		p = b.newPage(root, id, opener)
	}
	if err := b.connect(ctx, p); err != nil {
		b.mu.Lock()
		delete(b.windows, id)
		b.mu.Unlock()
		p.cancel()
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, fmt.Errorf("no page could be opened: %w", err)
	}
	if id == "" {
		p.mu.Lock()
		p.id = chromedp.FromContext(p.ctx).Target.TargetID
		p.mu.Unlock()
	}
	if opener == nil {
		b.noPasskeys(ctx, p)
	} else {
		go func() { // a window that asks something is connected to only after the answer
			if p.awaitReady(p.ctx) == nil {
				b.noPasskeys(p.ctx, p)
			}
		}()
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	delete(b.windows, id)
	p.name = b.newName()
	b.pages[p.name] = p
	return p, nil
}

// noPasskeys keeps away Chromium's window for a passkey, which nobody sees and which keeps the keyboard. With passkeys
// emulated and no authenticator there is no window, and the site's request ends at its own time limit.
func (b *Browser) noPasskeys(ctx context.Context, p *webPage) {
	ctx, cancel := within(p.ctx, ctx)
	defer cancel()
	if _, err := chromedp.Call(ctx, webauthn.Enable, webauthn.EnableParams{}); err != nil && p.ctx.Err() == nil {
		b.opts.Logger.Warn("a page's passkey requests may take its keyboard", "err", err)
	}
}

// lose remembers the pages of a Chromium that ended. The caller holds mu.
func (b *Browser) lose() {
	for _, p := range b.pages {
		p.record.add(event{Time: now(), Kind: "ended", Text: "Chromium ended"})
		b.remember(p)
	}
}

// drop closes a page and forgets it.
func (b *Browser) drop(p *webPage) {
	b.mu.Lock()
	if b.pages[p.name] == p {
		delete(b.pages, p.name)
		b.remember(p)
	}
	b.mu.Unlock()
	p.cancel()
}

// adopt makes pages of the tabs that p opened (a link to a new tab, a sign-in window), and
// forgets pages that closed themselves. Beyond maxPages a new tab is closed.
func (b *Browser) adopt(ctx context.Context, p *webPage) (opened []*webPage, refused int) {
	b.mu.Lock()
	root, first := b.root, b.first
	b.mu.Unlock()
	if root == nil {
		return nil, 0
	}
	c, cancel := within(root, ctx)
	defer cancel()
	infos, err := chromedp.Targets(c)
	if err != nil {
		return nil, 0
	}
	open := map[target.ID]bool{}
	for _, i := range infos {
		open[i.TargetID] = true
	}
	b.mu.Lock()
	known := map[target.ID]bool{first: true}
	var gone []*webPage
	for _, q := range b.pages {
		known[q.id] = true
		if !open[q.id] {
			gone = append(gone, q)
		}
	}
	count := len(b.pages) - len(gone)
	b.mu.Unlock()
	for _, q := range gone {
		b.drop(q)
	}
	for _, i := range infos {
		if i.Type != "page" || known[i.TargetID] || i.OpenerID != p.id {
			continue
		}
		if count >= maxPages {
			refused++
			_, _ = chromedp.CallBrowser(c, target.CloseTarget, target.CloseTargetParams{TargetID: i.TargetID})
			continue
		}
		if q, err := b.attach(ctx, root, i.TargetID, p); err == nil {
			p.mu.Lock()
			p.windows = append(p.windows, q)
			p.mu.Unlock()
			opened = append(opened, q)
			count++
		}
	}
	return opened, refused
}

var errNoPages = errors.New("no page is open here. Open one with browser_look and url")

// page finds the page a call names, or the only one.
func (b *Browser) page(name string) (*webPage, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.root == nil || b.root.Err() != nil {
		b.lose()
		b.pages = map[string]*webPage{}
	}
	name = strings.ToLower(strings.TrimSpace(name))
	if p := b.pages[name]; p != nil {
		return p, nil
	}
	switch {
	case len(b.pages) == 0:
		return nil, errNoPages
	case name != "":
		return nil, fmt.Errorf("no page here is called %q.\n\n%s", name, b.list())
	case len(b.pages) > 1:
		return nil, fmt.Errorf("several pages are open: name yours with page.\n\n%s", b.list())
	}
	for _, p := range b.pages {
		return p, nil
	}
	return nil, errNoPages
}

// list names Claude's pages, newest used first. The caller holds mu.
func (b *Browser) list() string {
	if len(b.pages) == 0 {
		return "No page is open here."
	}
	pages := make([]*webPage, 0, len(b.pages))
	for _, p := range b.pages {
		pages = append(pages, p)
	}
	slices.SortFunc(pages, func(x, y *webPage) int { return y.lastUsed().Compare(x.lastUsed()) })
	out := "Open pages here:"
	for _, p := range pages {
		p.mu.Lock()
		out += fmt.Sprintf("\n- %s: %s — %s (used %s ago)", p.name, oneLine(p.title, 80), oneLine(p.url, 200), time.Since(p.used).Round(time.Second))
		p.mu.Unlock()
	}
	return out
}
