package browser

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

const (
	deadlineMS = 30_000
	// answerWithin leaves time to say what happened before the relay's own limit.
	answerWithin = 26 * time.Second
)

var actions = []string{"click", "type", "select", "key", "hover", "scroll", "dialog", "close"}

var directions = []string{"down", "up", "left", "right", "top", "bottom"}

// Tools are browser_look and browser_act, named and used like the Mac's.
func (b *Browser) Tools() []tools.Tool {
	list := b.pageTools()
	if b.opts.Logins != nil {
		list = append(list, b.loginTools()...)
	}
	for i, t := range list { // as each answer leaves, so it doesn't matter how a page's words got into it
		list[i].Run = func(ctx context.Context, args tools.Args) tools.Result { return b.hidden.blank(t.Run(ctx, args)) }
	}
	return list
}

func (b *Browser) pageTools() []tools.Tool {
	return []tools.Tool{
		{
			Def: tools.Make(tools.Spec{
				Name: "browser_look", Title: "Read the Web",
				Description: "Opens and reads web pages in a browser of Claude's own that nobody sees. It keeps its own sign-ins from one call to the next and across restarts; it has none of the owner's from other browsers. " +
					"With url: opens that page in a new page and answers with its name, like p4k2; with url and page, opens it in that page. " +
					"Pass page on every later call (other chats may have pages open too; with several open, a call without page is refused with the list). " +
					"With back: goes back. With nothing else: reads the page. Answers with the page's text and the links, buttons and fields on it, each with a reference like e12 for browser_act; " +
					"those in a frame the page itself can't read (an embedded sign-in form, a check that you are human) say whose frame it is and have references like f1e3. " +
					"Long pages come in parts; pass offset to read on. tabs: lists Claude's pages. screenshot: shows the page as an image. " +
					"A page's confirm or prompt that Claude didn't answer in advance waits: the answer says what it asks, and browser_act action dialog answers it.",
				Input: map[string]any{
					"url":        tools.String("A page to open"),
					"page":       tools.String("Claude's page to use, by the name an earlier answer gave, like p4k2"),
					"back":       tools.Bool("Go back to the previous page"),
					"tabs":       tools.Bool("List Claude's pages"),
					"screenshot": tools.Bool("Show the page as an image"),
					"offset":     tools.Integer("Read the page from this character"),
				},
				ReadOnly: true, OpenWorld: true, DeadlineMS: deadlineMS,
			}),
			Run: b.look,
		},
		{
			Def: tools.Make(tools.Spec{
				Name: "browser_act", Title: "Act on the Page",
				Description: "Acts on one of Claude's pages, then answers with the page. action: click (ref: a link or button), type (ref: a field, text; submit presses Enter afterwards), " +
					"select (ref: a list, options: the texts to choose, several in a list that takes several), key (keys: like \"Enter\", \"Tab Tab\", \"Escape\", \"ArrowDown\", \"ctrl+a\", pressed in ref or the focused field), " +
					"hover (ref), scroll (direction: down, up, left, right, top, bottom; amount in pixels; ref to scroll inside an element), " +
					"dialog (answers the dialog the page waits on: confirm true for OK or false for Cancel, prompt_text for a prompt), close (closes the page). " +
					"Clicks and keys are a real mouse's and keyboard's: a click scrolls the element into view and presses at its middle, landing on whatever is drawn there (the answer says when that isn't the element); " +
					"type clicks the field, selects what it holds and types over it. An alert is dismissed and told; confirm and prompt_text answer a dialog the action brings up in advance (also up to 5 seconds later); " +
					"otherwise a confirm or prompt waits for Claude's answer (Cancel after 5 minutes). Files can't be uploaded or downloaded, and scripts can't be run, in this browser.",
				Input: map[string]any{
					"action":      tools.Enum(actions, "What to do"),
					"page":        tools.String("Claude's page, by the name browser_look gave, like p4k2"),
					"ref":         tools.String("The element's reference from browser_look, like e12 (or f1e3 in a frame)"),
					"text":        tools.String("For type: the text, or the option to choose"),
					"submit":      tools.Bool("For type: press Enter afterwards"),
					"confirm":     tools.Bool("OK (true) or Cancel (false) to a confirm dialog: for dialog, or in advance for this action"),
					"prompt_text": tools.String("The text for a prompt dialog: for dialog, or in advance for this action"),
					"options":     map[string]any{"type": "array", "items": map[string]any{"type": "string"}, "description": "For select: the texts of the options to choose"},
					"keys":        tools.String("For key: the keys, several apart by spaces"),
					"direction":   tools.Enum(directions, "For scroll"),
					"amount":      tools.Integer("For scroll: pixels; without it, most of a screenful"),
				},
				Required: []string{"action"}, Destructive: true, OpenWorld: true, DeadlineMS: deadlineMS,
			}),
			Run: b.act,
		},
	}
}

// problem turns a failure into words for Claude.
func (b *Browser) problem(p *webPage, err error) tools.Result {
	if errors.Is(err, context.DeadlineExceeded) || errors.Is(err, context.Canceled) {
		s := fmt.Sprintf("The page didn't answer within %d seconds. Part of the action may have happened: read the page to see.", int(b.limit.Seconds()))
		if p != nil {
			s += " Page: " + p.name + "."
		}
		return tools.Failf("%s", s)
	}
	return tools.Failf("%s.", strings.TrimSuffix(err.Error(), "."))
}

func (b *Browser) look(ctx context.Context, args tools.Args) tools.Result {
	ctx, cancel := context.WithTimeout(ctx, b.limit)
	defer cancel()
	to, err1 := args.String("url")
	name, err2 := args.String("page")
	back, err3 := args.Bool("back", false)
	tabs, err4 := args.Bool("tabs", false)
	shot, err5 := args.Bool("screenshot", false)
	offset, err6 := args.Int("offset", 0, 0, 1<<30)
	if err := errors.Join(err1, err2, err3, err4, err5, err6); err != nil {
		return tools.Failf("%v.", err)
	}
	if tabs {
		b.mu.Lock()
		defer b.mu.Unlock()
		return tools.Text(b.list())
	}
	if to != "" {
		var err error
		if to, err = address(to); err != nil {
			return tools.Failf("%v.", err)
		}
	}
	var p *webPage
	var err error
	fresh := to != "" && strings.TrimSpace(name) == ""
	if fresh {
		p, err = b.open(ctx)
	} else {
		p, err = b.page(name)
	}
	if err != nil {
		return b.problem(nil, err)
	}
	if err := p.enter(ctx); err != nil {
		return b.problem(p, err)
	}
	defer p.leave()
	err = nil
	switch {
	case to != "":
		err = p.do(ctx, func(ctx context.Context) error { return p.goTo(ctx, to) })
		if err != nil && fresh && !errors.Is(err, errAsked) {
			b.drop(p) // an empty page nobody asked for
			return b.problem(nil, err)
		}
	case back:
		err = p.do(ctx, p.back)
	}
	if err != nil && !errors.Is(err, errAsked) {
		return b.problem(p, err)
	}
	return b.show(ctx, p, "", offset, shot)
}

func (b *Browser) act(ctx context.Context, args tools.Args) tools.Result {
	ctx, cancel := context.WithTimeout(ctx, b.limit)
	defer cancel()
	action, err1 := args.String("action")
	name, err2 := args.String("page")
	ref, err3 := args.String("ref")
	text, err4 := args.String("text")
	submit, err5 := args.Bool("submit", false)
	ok, err6 := args.Bool("confirm", args.Has("prompt_text"))
	prompt, err7 := args.String("prompt_text")
	options, err8 := args.Strings("options")
	keys, err9 := args.String("keys")
	direction, err10 := args.String("direction")
	amount, err11 := args.Int("amount", 0, 0, 1_000_000)
	if err := errors.Join(err1, err2, err3, err4, err5, err6, err7, err8, err9, err10, err11); err != nil {
		return tools.Failf("%v.", err)
	}
	if !slices.Contains(actions, action) {
		return tools.Failf("action must be one of %s, not %q.", strings.Join(actions, ", "), action)
	}
	if ref == "" && slices.Contains([]string{"click", "type", "select", "hover"}, action) {
		return tools.Failf("%s needs ref: the element's reference from browser_look, like e12.", action)
	}
	p, err := b.page(name)
	if err != nil {
		return b.problem(nil, err)
	}
	if err := p.enter(ctx); err != nil {
		return b.problem(p, err)
	}
	defer p.leave()
	decided := args.Has("confirm") || args.Has("prompt_text")
	reply := answer{ok: ok, text: prompt}

	var step func(ctx context.Context) (string, error)
	switch action {
	case "close":
		b.drop(p)
		return tools.Text("Closed page " + p.name + ".")
	case "dialog":
		if !decided {
			return tools.Failf("dialog needs confirm (true for OK, false for Cancel) or prompt_text.")
		}
		said, err := p.answerDialog(reply)
		if err != nil {
			return b.problem(p, err)
		}
		return b.show(ctx, p, said, 0, false)
	case "click":
		step = func(ctx context.Context) (string, error) { return p.click(ctx, ref) }
	case "hover":
		step = func(ctx context.Context) (string, error) { return p.hover(ctx, ref) }
	case "type":
		if _, given := args["text"]; !given {
			return tools.Failf("type needs text (empty text empties the field).")
		}
		step = func(ctx context.Context) (string, error) { return p.typeText(ctx, ref, text, submit) }
	case "select":
		if len(options) == 0 && text != "" {
			options = []string{text}
		}
		if len(options) == 0 {
			return tools.Failf("select needs options: the texts to choose.")
		}
		step = func(ctx context.Context) (string, error) { return p.choose(ctx, ref, options) }
	case "key":
		presses, err := parseKeys(keys)
		if err != nil {
			return tools.Failf("%v.", err)
		}
		step = func(ctx context.Context) (string, error) {
			if ref != "" {
				if err := p.focus(ctx, ref); err != nil {
					return "", err
				}
			}
			return "Pressed " + oneLine(keys, 200) + ".", p.keys(ctx, presses)
		}
	case "scroll":
		if !slices.Contains(directions, direction) {
			return tools.Failf("scroll needs direction: one of %s, not %q.", strings.Join(directions, ", "), direction)
		}
		step = func(ctx context.Context) (string, error) { return p.scroll(ctx, ref, direction, amount) }
	}
	if decided {
		p.inAdvance(&reply)
	} else {
		p.inAdvance(nil)
	}
	defer p.advanceEnds()
	// Handed over by a channel: a step ended by a dialog may still be finishing.
	said := make(chan string, 1)
	err = p.do(ctx, func(ctx context.Context) error {
		s, err := step(ctx)
		said <- s
		return err
	})
	if errors.Is(err, errAsked) {
		return b.show(ctx, p, "The page asked something during "+action+", which stopped there.", 0, false)
	}
	if err != nil {
		return b.problem(p, err)
	}
	return b.show(ctx, p, <-said, 0, false)
}

// show answers with what was done, the page's dialogs, and the page as it is now.
func (b *Browser) show(ctx context.Context, p *webPage, said string, offset int, shot bool) tools.Result {
	type view struct {
		body    string
		picture []byte
		still   bool

		unemptied bool
		secret    bool // the page shows what was typed for Claude, so there is no picture
	}
	seen := make(chan view, 1) // a step ended by a dialog may still be finishing
	err := p.do(ctx, func(ctx context.Context) error {
		var v view
		var err error
		defer func() { seen <- v }()
		if v.still, err = p.settle(ctx); err != nil {
			return err
		}
		// Whatever stopped an earlier call, a password it typed is gone before the page is read.
		v.unemptied = p.emptyTyped(ctx) != nil
		if shot {
			// A picture can't be blanked. Asked before and after: the page can change meanwhile.
			for i := range 2 {
				if v.secret, err = p.shows(ctx, &b.hidden); err != nil || v.secret {
					v.picture = nil
					return err
				}
				if i == 0 {
					if v.picture, err = p.screenshot(ctx); err != nil {
						return err
					}
				}
			}
		} else {
			v.body, err = p.read(ctx, offset)
		}
		return err
	})
	var v view
	if err == nil {
		v = <-seen
	}
	asked := errors.Is(err, errAsked)
	var opened []*webPage
	refused := 0
	if !asked {
		opened, refused = b.adopt(ctx, p)
	}
	b.mu.Lock()
	root, alive := b.root, b.pages[p.name] == p
	b.mu.Unlock()
	if root != nil {
		go b.keepSessions(root)
	}
	p.mu.Lock()
	lines := p.told
	p.told = nil
	d := p.dialog
	p.mu.Unlock()
	if said != "" {
		lines = append([]string{said}, lines...)
	}
	for _, q := range opened {
		lines = append(lines, fmt.Sprintf("The page opened another, now page %s: read it with browser_look.", q.name))
	}
	if refused > 0 {
		lines = append(lines, fmt.Sprintf("The page opened another, which was closed: %d pages are open, the most at once.", maxPages))
	}
	switch {
	case asked && d != nil:
		lines = append(lines, fmt.Sprintf("Page %s asks (%s): %q. It waits for your answer: browser_act, action dialog, with confirm or prompt_text.", p.name, d.kind, oneLine(d.message, 500)))
	case !alive:
		lines = append(lines, "Page "+p.name+" closed itself.")
	case err != nil:
		r := b.problem(p, err)
		return tools.Failf("%s", strings.TrimSpace(strings.Join(lines, "\n")+"\n"+r.Content[0]["text"].(string)))
	case v.secret:
		lines = append(lines, "There is no picture: the page shows a password or code that Latchkey typed, or has parts Latchkey couldn't check for one. Read it as text (browser_look without screenshot).")
	case v.unemptied:
		lines = append(lines, "Latchkey couldn't empty the field it typed into; the next call to this page tries again.")
	case v.still:
		lines = append(lines, "The page was still loading or changing when this was read.")
	}
	head := strings.Join(lines, "\n")
	if v.picture != nil {
		r := tools.Image(v.picture, "image/jpeg")
		r.Content = append([]tools.Content{{"type": "text", "text": strings.TrimSpace(head + "\nPage " + p.name + ", as it looks now.")}}, r.Content...)
		return r
	}
	if head != "" && v.body != "" {
		head += "\n\n"
	}
	return tools.Text(head + v.body)
}
