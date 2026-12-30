package browser

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	cdpbrowser "github.com/chromedp/cdproto/browser"
	"github.com/chromedp/cdproto/cdp"
	"github.com/chromedp/cdproto/fetch"
	"github.com/chromedp/cdproto/network"
	cdppage "github.com/chromedp/cdproto/page"
	"github.com/chromedp/cdproto/target"
	"github.com/chromedp/chromedp"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/files"
)

// Saving files from pages, as the Mac's browser does (docs/requirements/browser.md, FR-475 to
// FR-477). Chromium writes each file into a folder of Latchkey's own, and the file gets its name in
// Downloads only once it is whole.

const (
	// maxSaved is the most bytes of the files arriving at one time.
	maxSaved = 500_000_000
	// saveWithin is the longest a file may take to arrive.
	saveWithin = 10 * time.Minute
	// savesPerAction is the most files one action may bring.
	savesPerAction = 5
	// afterAction is how long after Claude's action a page may still start a save.
	afterAction = 5 * time.Second
	// waitForSaves is the most an answer waits for files that are arriving.
	waitForSaves = 20 * time.Second
)

// save is one file on its way from a page.
type save struct {
	guid    string
	page    *webPage // nil until it is known whose it is
	name    string   // the website's
	started time.Time
	got     int64
	stop    string        // why it was stopped, once it was
	said    string        // what Claude is told, once it has ended
	over    chan struct{} // closed then, once nothing of the file is left behind
	known   chan struct{} // closed once page is settled, and whether it may be kept
}

func (s *save) done() bool {
	select {
	case <-s.over:
		return true
	default:
		return false
	}
}

// Allow sets what Files allows on this server, which holds for a page's files too: reading, to give a
// page one; changing, to save one. What is arriving and no longer allowed is stopped.
func (b *Browser) Allow(filesLevel string) {
	b.mu.Lock()
	b.filesLevel = filesLevel
	b.mu.Unlock()
	if filesLevel != config.FilesWrite {
		b.StopSaves()
	}
}

// StopSaves ends every save that is running, and keeps nothing of it.
func (b *Browser) StopSaves() {
	b.mu.Lock()
	stop := make([]*save, 0, len(b.saves))
	for _, s := range b.saves {
		stop = append(stop, s)
	}
	b.mu.Unlock()
	for _, s := range stop {
		b.stopSave(s, "the server's owner stopped it")
	}
}

func (b *Browser) sends() bool {
	return b.opts.Files != nil && (b.filesLevel == config.FilesRead || b.filesLevel == config.FilesWrite)
}

func (b *Browser) keeps() bool {
	return b.opts.Files != nil && b.opts.Downloads != "" && b.filesLevel == config.FilesWrite
}

// takeSaves has Chromium put files in a folder of Latchkey's own and tell of each.
func (b *Browser) takeSaves(root context.Context) error {
	params := cdpbrowser.SetDownloadBehaviorParams{Behavior: cdpbrowser.SetDownloadBehaviorBehaviorDeny}
	if b.opts.Downloads != "" {
		// What an earlier Chromium left there is nobody's any more.
		if err := os.RemoveAll(b.opts.Saving); err != nil {
			return err
		}
		if err := os.MkdirAll(b.opts.Saving, 0o700); err != nil {
			return err
		}
		if err := chromedp.ListenBrowser(root, func(ev any) { b.saveEvent(root, ev) }); err != nil {
			return err
		}
		params = cdpbrowser.SetDownloadBehaviorParams{
			Behavior: cdpbrowser.SetDownloadBehaviorBehaviorAllowAndName, DownloadPath: b.opts.Saving, EventsEnabled: ptr(true),
		}
	}
	_, err := chromedp.CallBrowser(root, cdpbrowser.SetDownloadBehavior, params)
	return err
}

// saveEvent runs on the goroutine that reads Chromium's messages, so what asks Chromium runs beside it.
func (b *Browser) saveEvent(root context.Context, ev any) {
	switch e := ev.(type) {
	case *target.EventTargetCreated:
		if e.TargetInfo.OpenerID != "" {
			b.mu.Lock()
			b.openers[e.TargetInfo.TargetID] = e.TargetInfo.OpenerID
			b.mu.Unlock()
		}
	case *target.EventTargetDestroyed: // its file's start may still be on its way to admit
		time.AfterFunc(time.Minute, func() {
			b.mu.Lock()
			delete(b.openers, e.TargetID)
			b.mu.Unlock()
		})
	case *cdpbrowser.EventDownloadWillBegin:
		s := &save{guid: e.GUID, name: e.SuggestedFilename, started: time.Now(), over: make(chan struct{}), known: make(chan struct{})}
		b.mu.Lock()
		b.saves[e.GUID] = s
		b.mu.Unlock()
		time.AfterFunc(saveWithin, func() {
			b.stopSave(s, fmt.Sprintf("it was still arriving after %d minutes", int(saveWithin.Minutes())))
		})
		go b.admit(root, s, e.FrameID)
	case *cdpbrowser.EventDownloadProgress:
		b.mu.Lock()
		s := b.saves[e.GUID]
		var all int64
		if s != nil {
			s.got = int64(e.ReceivedBytes)
			for _, x := range b.saves {
				all += x.got
			}
		}
		b.mu.Unlock()
		switch {
		case s == nil:
			// Stopped before Chromium had written it: its files come after end has looked for them.
			if e.State != cdpbrowser.DownloadProgressStateInProgress {
				go b.discard(e.GUID)
			}
		case e.State == cdpbrowser.DownloadProgressStateCompleted:
			go b.finish(s)
		case e.State == cdpbrowser.DownloadProgressStateCanceled:
			go b.end(s, "")
		case all > maxSaved || int64(e.TotalBytes) > maxSaved:
			go b.stopSave(s, fmt.Sprintf("Latchkey saves at most %d MB at a time", maxSaved/1_000_000))
		}
	}
}

// admit finds whose save it is and stops one that Claude's action didn't bring.
func (b *Browser) admit(root context.Context, s *save, frame cdp.FrameID) {
	ctx, cancel := context.WithTimeout(root, 5*time.Second)
	defer cancel()
	p, foreign := b.whose(ctx, frame)
	b.mu.Lock()
	keeps := b.keeps()
	b.mu.Unlock()
	why := ""
	switch {
	case p == nil:
		why = "it isn't known which page started it"
	case !keeps:
		why = "the server's owner lets you change no files"
	case foreign:
		why = "a frame of another site started it"
	default:
		why = p.admits(s.started)
	}
	b.mu.Lock()
	s.page = p
	b.mu.Unlock()
	if p != nil {
		p.mu.Lock()
		p.saves = append(p.saves, s)
		p.mu.Unlock()
	}
	if why != "" {
		b.stopSave(s, why)
	}
	close(s.known)
}

// whose is the page that a frame belongs to; foreign when it is another site's frame in it.
func (b *Browser) whose(ctx context.Context, frame cdp.FrameID) (p *webPage, foreign bool) {
	b.mu.Lock()
	pages := make([]*webPage, 0, len(b.pages))
	for _, q := range b.pages {
		pages = append(pages, q)
	}
	opener := b.openers[target.ID(frame)]
	b.mu.Unlock()
	for _, q := range pages {
		if string(q.id) == string(frame) || (opener != "" && q.id == opener) { // a link to a file may open a tab for it
			return q, false
		}
	}
	infos, _ := chromedp.Targets(ctx)
	for _, i := range infos {
		if string(i.TargetID) != string(frame) {
			continue
		}
		for _, q := range pages {
			if i.Type == "iframe" && q.holds(ctx, i.ParentFrameID) {
				return q, true
			}
		}
	}
	for _, q := range pages { // a frame in the page's own process, so of its site
		if q.holds(ctx, frame) {
			return q, false
		}
	}
	return nil, false
}

// holds reports whether the page's own process has the frame.
func (p *webPage) holds(ctx context.Context, frame cdp.FrameID) bool {
	c, cancel := within(p.ctx, ctx)
	defer cancel()
	tree, err := chromedp.Call(c, cdppage.GetFrameTree, cdp.Empty{})
	if err != nil {
		return false
	}
	var in func(t *cdppage.FrameTree) bool
	in = func(t *cdppage.FrameTree) bool {
		if t == nil || t.Frame == nil {
			return false
		}
		if t.Frame.ID == frame {
			return true
		}
		for _, c := range t.ChildFrames {
			if in(c) {
				return true
			}
		}
		return false
	}
	return in(tree.FrameTree)
}

// admits reports why a save that started then isn't one of Claude's last action, "" when it is.
func (p *webPage) admits(started time.Time) string {
	p.mu.Lock()
	defer p.mu.Unlock()
	switch {
	case p.acted.IsZero() || (!p.actEnds.IsZero() && started.After(p.actEnds)):
		return "the page started it on its own, not during your action"
	case p.brought >= savesPerAction:
		return fmt.Sprintf("one action saves at most %d files", savesPerAction)
	}
	p.brought++
	return ""
}

// acting marks the start of an action of Claude's, during which the page may save files.
func (p *webPage) acting() (ended func()) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.acted, p.actEnds, p.brought = time.Now(), time.Time{}, 0
	var once sync.Once // a step that finishes late must not end a later action
	return func() {
		once.Do(func() {
			p.mu.Lock()
			p.actEnds = time.Now().Add(afterAction)
			p.mu.Unlock()
		})
	}
}

// opening marks that Claude goes to another page: what it starts by itself isn't saved.
func (p *webPage) opening() {
	p.mu.Lock()
	p.acted = time.Time{}
	p.mu.Unlock()
}

func (b *Browser) stopSave(s *save, why string) {
	b.mu.Lock()
	if s.stop != "" || s.said != "" {
		b.mu.Unlock()
		return
	}
	s.stop = why
	root := b.root
	b.mu.Unlock()
	if root != nil {
		ctx, cancel := context.WithTimeout(root, 5*time.Second)
		defer cancel()
		_, _ = chromedp.CallBrowser(ctx, cdpbrowser.CancelDownload, cdpbrowser.CancelDownloadParams{GUID: s.guid})
	}
	b.end(s, "")
}

// finish gives a file that has arrived its name.
func (b *Browser) finish(s *save) {
	select { // whether it may be kept is known a moment later than a small file is here
	case <-s.known:
	case <-time.After(6 * time.Second):
	}
	b.mu.Lock()
	stopped := s.stop != "" || s.page == nil || !b.keeps()
	b.mu.Unlock()
	if stopped {
		b.end(s, "")
		return
	}
	path, err := files.SaveNew(filepath.Join(b.opts.Saving, s.guid), b.opts.Downloads, s.name)
	if err != nil {
		b.opts.Logger.Warn("a page's file wasn't saved", "err", err)
		b.end(s, fmt.Sprintf("The page's file %s wasn't saved: %v.", siteName(s.name), err))
		return
	}
	b.end(s, fmt.Sprintf("Saved %s to %s (the website's name for it). files_read reads it.", megabytes(s.got), path))
}

// end settles what Claude is told, and removes what a save that was stopped left.
func (b *Browser) end(s *save, said string) {
	b.mu.Lock()
	if s.said != "" {
		b.mu.Unlock()
		return
	}
	switch {
	case said != "":
	case s.stop != "":
		said = fmt.Sprintf("The page's file %s wasn't saved: %s.", siteName(s.name), s.stop)
	default:
		said = fmt.Sprintf("The page's file %s broke off, so nothing was saved.", siteName(s.name))
	}
	s.said = said
	delete(b.saves, s.guid)
	b.mu.Unlock()
	defer close(s.over) // last: the answer that waits for it may say that nothing is left
	b.opts.Logger.Info("a page's file", "saved", strings.HasPrefix(said, "Saved"), "bytes", s.got, "ms", time.Since(s.started).Milliseconds())
	b.discard(s.guid)
}

// discard removes what Chromium wrote of a file that isn't kept, or that was moved to Downloads.
func (b *Browser) discard(guid string) {
	for _, f := range []string{guid, guid + ".crdownload"} {
		if err := os.Remove(filepath.Join(b.opts.Saving, f)); err != nil && !errors.Is(err, os.ErrNotExist) {
			b.opts.Logger.Warn("a page's file is left over", "err", err)
		}
	}
}

func siteName(name string) string { return fmt.Sprintf("%q", oneLine(name, 200)) }

func megabytes(n int64) string {
	switch {
	case n < 1_000:
		return fmt.Sprintf("%d bytes", n)
	case n < 1_000_000:
		return fmt.Sprintf("%.1f KB", float64(n)/1e3)
	}
	return fmt.Sprintf("%.1f MB", float64(n)/1e6)
}

// savesNow waits for the page's files that are arriving, within reason, and tells of each: once when it
// is over, and each time while it still arrives.
func (p *webPage) savesNow(ctx context.Context, wait bool) []string {
	limit := time.NewTimer(waitForSaves)
	defer limit.Stop()
	if !wait {
		limit.Reset(0)
	}
	if d, ok := ctx.Deadline(); ok && wait {
		limit.Reset(min(waitForSaves, max(0, time.Until(d)-6*time.Second))) // the page is read after this
	}
	p.mu.Lock()
	saves := p.saves
	p.mu.Unlock()
	for _, s := range saves {
		select {
		case <-s.over:
			continue
		case <-limit.C:
		case <-ctx.Done():
		}
		break
	}
	var told []string
	p.mu.Lock()
	defer p.mu.Unlock()
	kept := p.saves[:0:0]
	for _, s := range p.saves {
		if s.done() {
			told = append(told, s.said)
			continue
		}
		kept = append(kept, s)
		told = append(told, fmt.Sprintf("The page's file %s is still arriving; a later answer from this page says how it ended.", siteName(s.name)))
	}
	p.saves = kept
	return told
}

// download saves what a link points to, an address, or what the page itself shows. The page stays
// where it is.
func (p *webPage) download(ctx context.Context, ref, address string) (string, error) {
	f := p.main()
	inner := ""
	if ref != "" {
		var err error
		if f, inner, err = p.find(ctx, ref); err != nil {
			return "", err
		}
	}
	if address == "" {
		var at struct {
			Found bool   `json:"found"`
			URL   string `json:"url"`
		}
		if err := f.call(ctx, &at, "source", inner); err != nil {
			return "", err
		}
		switch {
		case !at.Found:
			return "", fmt.Errorf("%s %w", ref, errGone)
		case at.URL == "":
			return "", fmt.Errorf("%s points to no file. If it makes one when pressed, click it: the file is then saved", ref)
		}
		address = at.URL
	}
	u, err := url.Parse(address)
	if err != nil {
		return "", errors.New("that isn't an address")
	}
	switch u.Scheme {
	case "blob", "data": // the page made it, so only the page can hand it over
		var ok bool
		return "", f.call(ctx, &ok, "saveOwn", address)
	case "http", "https":
	default:
		return "", fmt.Errorf("only web addresses can be saved, not %s", u.Scheme)
	}
	return "", p.saveAddress(ctx, address)
}

// keepPicture saves what a look with screenshot shows as a file in Downloads.
func (b *Browser) keepPicture(ctx context.Context, p *webPage) (string, error) {
	// Whatever stopped an earlier call, a password it typed is gone before the page is drawn.
	if p.emptyTyped(ctx) != nil {
		return "", errors.New("nothing was saved: Latchkey couldn't empty the field it typed into; the next call to this page tries again")
	}
	jpeg, secret, err := p.picture(ctx, &b.hidden)
	switch {
	case err != nil:
		return "", err
	case secret:
		return "", errors.New("nothing was saved: t" + noPicture[1:])
	}
	var title string
	if err := p.main().call(ctx, &title, "title"); err != nil {
		return "", err
	}
	secret = b.hidden.in(title) // it may have changed since the page was checked
	if title = oneLine(title, 80); title == "" || secret {
		title = "page"
	}
	b.mu.Lock()
	keeps := b.keeps() // the owner may have turned it off meanwhile
	b.mu.Unlock()
	if !keeps {
		return "", errors.New("nothing was saved: the server's owner lets you change no files")
	}
	part, err := os.CreateTemp(b.opts.Saving, "picture-")
	if err != nil {
		return "", err
	}
	defer func() { _ = os.Remove(part.Name()) }()
	_, err = part.Write(jpeg)
	if err := errors.Join(err, part.Close()); err != nil {
		return "", err
	}
	path, err := files.SaveNew(part.Name(), b.opts.Downloads, title+".jpg")
	if err != nil {
		return "", fmt.Errorf("the picture wasn't saved: %w", err)
	}
	b.opts.Logger.Info("a page's picture", "saved", true, "bytes", len(jpeg))
	return fmt.Sprintf("Saved a picture of the page as it looks now, %s, to %s (named after the page's title, the website's words). files_read reads it.", megabytes(int64(len(jpeg))), path), nil
}

// saveAddress goes to the address as the page would, and has Chromium take what comes for a file
// whatever the server calls it, so it comes with the browser's sign-ins and the page stays.
func (p *webPage) saveAddress(ctx context.Context, address string) error {
	c, cancel := within(p.ctx, ctx)
	defer cancel()
	refused := make(chan int64, 1)
	// The listener stays until Chromium holds nothing more for it: what is held and not let go would never come.
	listening, deaf := context.WithCancel(p.ctx)
	defer deaf()
	err := chromedp.Listen(listening, func(ev any) {
		e, ok := ev.(*fetch.EventRequestPaused)
		if !ok || !answered(e) {
			return
		}
		go func() {
			mine := string(e.FrameID) == string(p.id)
			redirect := e.ResponseStatusCode >= 300 && e.ResponseStatusCode < 400
			switch {
			case e.ResponseErrorReason != "" || !mine || redirect:
				_, _ = chromedp.Call(listening, fetch.ContinueResponse, fetch.ContinueResponseParams{RequestID: e.RequestID})
			case e.ResponseStatusCode >= 400:
				refused <- e.ResponseStatusCode
				_, _ = chromedp.Call(listening, fetch.FailRequest, fetch.FailRequestParams{RequestID: e.RequestID, ErrorReason: network.ErrorReasonAborted})
			default:
				_, _ = chromedp.Call(listening, fetch.ContinueResponse, fetch.ContinueResponseParams{
					RequestID: e.RequestID, ResponseCode: e.ResponseStatusCode, ResponseHeaders: asFile(e.ResponseHeaders),
				})
			}
		}()
	})
	if err != nil {
		return err
	}
	defer func() {
		off, cancel := context.WithTimeout(p.ctx, 5*time.Second)
		defer cancel()
		_ = p.holdAnswers(off, false)
	}()
	if err := p.holdAnswers(c, true); err != nil {
		return err
	}
	p.mu.Lock()
	from := p.url
	p.mu.Unlock()
	res, err := chromedp.Call(c, cdppage.Navigate, cdppage.NavigateParams{URL: address, Referrer: from})
	select {
	case status := <-refused:
		return fmt.Errorf("the site answered %d (%s) for that address, so nothing was saved", status, http.StatusText(int(status)))
	default:
	}
	switch {
	case err != nil:
		return err
	case res.IsDownload:
		return nil
	case res.ErrorText != "":
		return fmt.Errorf("that address didn't answer with a file: %s", res.ErrorText)
	}
	return errors.New("that address gave no file")
}

// asFile is a response's headers with the one that says to save it, keeping the name the server gave.
func asFile(headers []*fetch.HeaderEntry) []*fetch.HeaderEntry {
	disposition := "attachment"
	out := make([]*fetch.HeaderEntry, 0, len(headers)+1)
	for _, h := range headers {
		if !strings.EqualFold(h.Name, "Content-Disposition") {
			out = append(out, h)
			continue
		}
		if _, params, found := strings.Cut(h.Value, ";"); found {
			disposition = "attachment;" + params
		}
	}
	return append(out, &fetch.HeaderEntry{Name: "Content-Disposition", Value: disposition})
}
