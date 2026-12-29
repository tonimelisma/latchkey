package browser

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

const (
	deadlineMS = 30_000
	// answerWithin leaves time to say what happened before the relay's own limit.
	answerWithin = 26 * time.Second
)

var actions = []string{"click", "type", "select", "key", "hover", "scroll", "script", "dialog", "close"}

// actionsNow adds what Files allows on this server.
func (b *Browser) actionsNow() []string {
	b.mu.Lock()
	defer b.mu.Unlock()
	out := slices.Clone(actions)
	if b.sends() {
		out = append(out, "upload")
	}
	if b.keeps() {
		out = append(out, "download")
	}
	return out
}

// aboutFiles is the description's part about them. What is off isn't mentioned.
func aboutFiles(actions []string) string {
	said := ""
	if slices.Contains(actions, "upload") {
		said += "upload gives the page files of the server (ref: a file field, or a place that takes dropped files; paths); nothing is sent until the page sends it. "
	}
	if slices.Contains(actions, "download") {
		said += "download saves a file in the server's Downloads folder (ref: a link; or url; or neither for what the page itself shows, like a PDF), and the answer names it for files_read; " +
			"with screenshot, a picture of the page as it looks now is saved instead, to keep or attach; " +
			"a file that the page offers during your action is saved there too, up to 500 MB. "
	}
	return said
}

// scriptFrom says where a script comes from: a file too, when Files gives pages files.
func scriptFrom(actions []string) string {
	if slices.Contains(actions, "upload") {
		return "code, or code_path: a file on the server"
	}
	return "code"
}

// scriptSaves says where a script puts what it gathers: in a file too, when Files lets pages save files.
func scriptSaves(actions []string) string {
	if slices.Contains(actions, "download") {
		return "with save_as, save(value) in the script adds a line of JSON to a file right away, which stays whatever happens to the page, and progress(\"40 of 212 read\") says how far it is"
	}
	return "what it gathers goes in a variable of window, which a short script can read meanwhile or in parts"
}

var directions = []string{"down", "up", "left", "right", "top", "bottom"}

// Tools are browser_look and browser_act, named and used like the Mac's.
func (b *Browser) Tools() []tools.Tool {
	list := b.pageTools()
	if b.opts.Logins != nil {
		list = append(list, b.loginTools()...)
	}
	for i, t := range list { // as each answer leaves, so it doesn't matter how a page's words got into it
		list[i].Run = func(ctx context.Context, args tools.Args) tools.Result {
			r := b.hidden.blank(t.Run(ctx, args))
			if goes := r.Goes; goes != nil {
				later := goes.Result
				goes.Result = func() tools.Result { return b.hidden.blank(later()) }
			}
			return r
		}
	}
	return list
}

func (b *Browser) pageTools() []tools.Tool {
	actions := b.actionsNow()
	list := []tools.Tool{
		{
			Def: tools.Make(tools.Spec{
				Name: "browser_look", Title: "Read the Web",
				Description: "Opens and reads web pages in a browser of your own that nobody sees. It keeps its own sign-ins from one call to the next and across restarts; it has none of the owner's from other browsers. " +
					"With url: opens that page in a new page and answers with its name, like p4k2; with url and page, opens it in that page. " +
					"Pass page on every later call (other chats may have pages open too; with several open, a call without page is refused with the list). " +
					"With back: goes back. With nothing else: reads the page. Answers with the page's text and the links, buttons and fields on it, each with a reference like e12 for browser_act; " +
					"those in a frame the page itself can't read (an embedded sign-in form or button) say whose frame it is and have references like f1e3. " +
					"Long pages come in parts; pass offset to read on. tabs: lists the open pages. screenshot: shows the page as an image. " +
					"A page's confirm or prompt that you didn't answer in advance waits: the answer says what it asks, and browser_act action dialog answers it.",
				Input: map[string]any{
					"url":        tools.String("A page to open"),
					"page":       tools.String("The page to use, by the name an earlier answer gave, like p4k2"),
					"back":       tools.Bool("Go back to the previous page"),
					"tabs":       tools.Bool("List the open pages"),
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
				Description: "Acts on one of your pages, then answers with the page, or says that it is as the last answer showed it. action: click (ref: a link or button; hold keeps the mouse button pressed that many seconds), type (ref: a field, text; submit presses Enter afterwards), " +
					"select (ref: a list, options: the texts to choose, several in a list that takes several), key (keys, pressed in ref or the focused field), " +
					"hover (ref), scroll (direction: down, up, left, right, top, bottom; amount in pixels; ref to scroll inside an element), " +
					"script (runs JavaScript in the page, once, and gives its last value; await works, also where the page forbids eval; " + scriptFrom(actions) + "; one that waits longer than about 20 seconds " +
					"goes on in the page after the answer, and browser_check gives its result: work on many addresses is one script with a loop that awaits each, since what a script starts and doesn't await isn't followed to its end; " +
					"give the pause between two of them as pause, which Latchkey keeps; " + scriptSaves(actions) + "), " +
					"dialog (answers the dialog the page waits on: confirm true for OK or false for Cancel, prompt_text for a prompt), close (closes the page). " +
					"Clicks and keys are a real mouse's and keyboard's: a click scrolls the element into view and presses at its middle, landing on whatever is drawn there (the answer says when that isn't the element); " +
					"type clicks the field, selects what it holds and types over it. An alert is dismissed and told; confirm and prompt_text answer a dialog the action brings up in advance (also up to 5 seconds later); " +
					"otherwise a confirm or prompt waits for your answer (Cancel after 5 minutes). " + strings.TrimSpace(aboutFiles(actions)),
				Input: map[string]any{
					"action":      tools.Enum(actions, "What to do"),
					"page":        tools.String("The page, by the name browser_look gave, like p4k2"),
					"ref":         tools.String("The element's reference from browser_look, like e12 (or f1e3 in a frame)"),
					"hold":        tools.Integer("For click: seconds to keep the button pressed, 1 to 15 (default: a plain click)"),
					"code":        tools.String("For script: a JavaScript expression or statements"),
					"pause":       tools.Number("For script: the least seconds between two pages that it asks a site for, by fetch or in a frame. Latchkey holds each back until then, counted from when the last one came, so the script itself doesn't wait"),
					"pause_most":  tools.Number("For script: the most seconds of that pause, when it should differ each time"),
					"text":        tools.String("For type: the text, or the option to choose"),
					"submit":      tools.Bool("For type: press Enter afterwards"),
					"confirm":     tools.Bool("OK (true) or Cancel (false) to a confirm dialog: for dialog, or in advance for this action"),
					"prompt_text": tools.String("The text for a prompt dialog: for dialog, or in advance for this action"),
					"options":     tools.List("For select: the texts of the options to choose"),
					"keys":        tools.List("For key: the keys, like Enter, Tab, Escape, ArrowDown, ctrl+a"),
					"direction":   tools.Enum(directions, "For scroll"),
					"amount":      tools.Integer("For scroll: pixels; without it, most of a screenful"),
				},
				Required: []string{"action"}, Destructive: true, OpenWorld: true, DeadlineMS: deadlineMS,
			}),
			Run: b.act,
		},
		checkTool(b.check),
	}
	input := list[1].Def.InputSchema.(map[string]any)["properties"].(map[string]any)
	if slices.Contains(actions, "upload") {
		input["paths"] = tools.List("For upload: the files' paths on the server")
		input["code_path"] = tools.String("For script: a JavaScript file on the server, instead of code")
	}
	if slices.Contains(actions, "download") {
		input["url"] = tools.String("For download: an address to save instead of a link")
		input["save_as"] = tools.String("For script: the name of a new file in the server's Downloads folder, like births.jsonl, for save(value) in the script. The script then runs as the body of a function: return gives its value")
		input["screenshot"] = tools.Bool("For download: save a picture of the page as it looks now")
	}
	return list
}

// problem turns a failure into words for Claude.
func (b *Browser) problem(p *webPage, err error) tools.Result {
	if errors.Is(err, context.DeadlineExceeded) || errors.Is(err, context.Canceled) {
		s := fmt.Sprintf("The page didn't answer within %d seconds. Part of the action may have happened: read the page to see.", int(b.limit.Seconds()))
		if p != nil {
			s += " Page: " + p.name + "." + p.freed()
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
		p.record.acts()
		p.opening()
		err = p.do(ctx, func(ctx context.Context) error { return p.goTo(ctx, to) })
		if err != nil && fresh && !errors.Is(err, errAsked) {
			b.drop(p) // an empty page nobody asked for
			return b.problem(nil, err)
		}
	case back:
		p.record.acts()
		err = p.do(ctx, p.back)
	}
	if err != nil && !errors.Is(err, errAsked) {
		return b.problem(p, err)
	}
	return b.show(ctx, p, "", "", offset, shot)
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
	keys, err9 := args.Texts("keys")
	direction, err10 := args.String("direction")
	amount, err11 := args.Int("amount", 0, 0, 1_000_000)
	paths, err12 := args.Strings("paths")
	from, err13 := args.String("url")
	hold, err14 := args.Int("hold", 0, 1, 15)
	code, err15 := args.String("code")
	codePath, err16 := args.String("code_path")
	picture, err17 := args.Bool("screenshot", false)
	least, err18 := args.Number("pause", 0, 0, maxPause)
	most, err19 := args.Number("pause_most", least, 0, maxPause)
	saveAs, err20 := args.String("save_as")
	if err := errors.Join(err1, err2, err3, err4, err5, err6, err7, err8, err9, err10, err11, err12, err13, err14, err15, err16, err17, err18, err19, err20); err != nil {
		return tools.Failf("%v.", err)
	}
	actions := b.actionsNow()
	if !slices.Contains(actions, action) {
		return tools.Failf("action must be one of %s, not %q.", strings.Join(actions, ", "), action)
	}
	if saveAs != "" {
		if action != "script" {
			return tools.Failf("save_as is for script.")
		}
		if !slices.Contains(actions, "download") {
			return tools.Failf("save_as needs Files to change files, which the server's owner doesn't allow. Nothing was run.")
		}
	}
	if from != "" {
		if action != "download" {
			return tools.Failf("url is for download. To open an address, use browser_look.")
		}
		if ref != "" {
			return tools.Failf("Give ref or url, not both.")
		}
		var err error
		if from, err = address(from); err != nil {
			return tools.Failf("%v.", err)
		}
	}
	if picture && (action != "download" || ref != "" || from != "") {
		return tools.Failf("screenshot is for download, without ref or url: it saves a picture of the page as it looks now. To see one, use browser_look with screenshot.")
	}
	var between *pause
	if most > 0 {
		if action != "script" {
			return tools.Failf("pause is for script.")
		}
		if most < least {
			return tools.Failf("pause_most can't be less than pause.")
		}
		between = &pause{least: time.Duration(least * float64(time.Second)), most: time.Duration(most * float64(time.Second))}
	}
	if hold > 0 && action != "click" {
		return tools.Failf("hold is for click.")
	}
	if action == "script" {
		if code, err1 = b.scriptOf(code, codePath); err1 != nil {
			return tools.Failf("%v. Nothing was run.", err1)
		}
	}
	if ref == "" && slices.Contains([]string{"click", "type", "select", "hover", "upload"}, action) {
		return tools.Failf("%s needs ref: the element's reference from browser_look, like e12.", action)
	}
	p, err := b.page(name)
	if errors.Is(err, errNoPages) && from != "" && name == "" {
		p, err = b.open(ctx)
	}
	if err != nil {
		return b.problem(nil, err)
	}
	if err := p.enter(ctx); err != nil {
		return b.problem(p, err)
	}
	defer p.leave()
	decided := args.Has("confirm") || args.Has("prompt_text")
	reply := answer{ok: ok, text: prompt}

	before := ""         // the page as it was, to say when a click changed nothing
	var began *scriptRun // the script this call runs
	var keeps func() (*keeping, error)
	if saveAs != "" {
		keeps = func() (*keeping, error) { return b.keepsIn(saveAs, p.touch) }
	}
	var step func(ctx context.Context) (string, error)
	switch action {
	case "close":
		b.drop(p)
		return tools.Text("Closed page " + p.name + ".")
	case "dialog":
		if !decided {
			return tools.Failf("dialog needs confirm (true for OK, false for Cancel) or prompt_text.")
		}
		said, err := p.answerDialog(ctx, reply)
		if err != nil {
			return b.problem(p, err)
		}
		return b.show(ctx, p, said, "", 0, false)
	case "click":
		step = func(ctx context.Context) (string, error) {
			was, err := p.read(ctx, 0)
			if err != nil {
				return "", err
			}
			said, err := p.click(ctx, ref, time.Duration(hold)*time.Second)
			before = was
			return said, err
		}
	case "script":
		began = p.begins(code)
		step = func(ctx context.Context) (string, error) { return p.script(ctx, code, between, began, keeps) }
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
			f, err := p.focus(ctx, ref)
			if err != nil {
				return "", err
			}
			return "Pressed " + oneLine(strings.Join(keys, " "), 200) + ".", p.keys(ctx, f, presses)
		}
	case "scroll":
		if !slices.Contains(directions, direction) {
			return tools.Failf("scroll needs direction: one of %s, not %q.", strings.Join(directions, ", "), direction)
		}
		step = func(ctx context.Context) (string, error) { return p.scroll(ctx, ref, direction, amount) }
	case "upload":
		if len(paths) == 0 {
			return tools.Failf("upload needs paths: the files on the server.")
		}
		for i := range paths {
			if paths[i], err = b.opts.Files.Attachable(paths[i]); err != nil {
				return tools.Failf("%v. The page got nothing.", err)
			}
		}
		step = func(ctx context.Context) (string, error) { return p.upload(ctx, ref, paths) }
	case "download":
		step = func(ctx context.Context) (string, error) { return p.download(ctx, ref, from) }
		if picture {
			step = func(ctx context.Context) (string, error) { return b.keepPicture(ctx, p) }
		}
	}
	p.record.acts()
	ended := p.acting()
	if decided {
		p.inAdvance(&reply)
	} else {
		p.inAdvance(nil)
	}
	defer p.advanceEnds()
	// Handed over by a channel: a step ended by a dialog may still be finishing.
	said := make(chan string, 1)
	err = p.do(ctx, func(ctx context.Context) error {
		p.letGo(ctx)
		// A password an earlier call couldn't empty is gone before anything runs in the page.
		if err := p.emptyTyped(ctx); err != nil {
			return fmt.Errorf("nothing was done: the page still holds what Latchkey typed, and it couldn't be emptied: %w", err)
		}
		s, err := step(ctx)
		ended()
		said <- s
		return err
	})
	ended() // also when the step never ran, because the page was already asking something
	asked := errors.Is(err, errAsked)
	if began != nil && (!began.alive.Load() || !asked && !began.running()) {
		p.forget(began) // it never ran, or its end is in this answer
	}
	if asked && began != nil && began.alive.Load() {
		return b.show(ctx, p, "The page asked something during the script, which goes on once that is answered. Get its result with browser_check, page "+p.name+".", "", 0, false)
	}
	if asked {
		return b.show(ctx, p, "The page asked something during "+action+", which stopped there.", "", 0, false)
	}
	if err != nil {
		return b.problem(p, err)
	}
	shown := b.show(ctx, p, <-said, before, 0, false)
	if began != nil && began.running() {
		shown.Goes = p.ongoing(began)
	}
	return shown
}

// asks tells Claude of a dialog that waits for it.
func asks(p *webPage, d *dialog) string {
	return fmt.Sprintf("Page %s asks (%s): %q. It waits for your answer: browser_act, page %s, action dialog, with confirm or prompt_text.", p.name, d.kind, oneLine(d.message, 500), p.name)
}

// show answers with what was done, the page's dialogs, and the page as it is now; was is the page before a click.
// Without said it is a look, which always shows the page; after an action a page that is as the last answer showed it is
// only named (FR-1768).
func (b *Browser) show(ctx context.Context, p *webPage, said, was string, offset int, shot bool) tools.Result {
	type view struct {
		body    string
		picture []byte
		still   bool

		unemptied bool
		secret    bool // the page shows what was typed for Claude, so there is no picture
	}
	began := time.Now()
	early, over := b.adopt(ctx, p) // a window that asks something at once stops this page too
	tabs := time.Since(began)
	still := make(chan bool, 1)
	err := p.do(ctx, func(ctx context.Context) error {
		s, err := p.settle(ctx)
		if err == nil && p.letRead(ctx) {
			// The rest of the call's time is for emptying the field and reading the page.
			short, cancel := context.WithTimeout(ctx, time.Second)
			defer cancel()
			if s, err = p.settle(short); ctx.Err() == nil && short.Err() != nil {
				s, err = true, nil
			}
		}
		still <- s
		return err
	})
	settled := time.Since(began)
	saves := p.savesNow(ctx, err == nil) // a page that asks something is answered first
	saved := time.Since(began)
	seen := make(chan view, 1) // a step ended by a dialog may still be finishing
	going := ""
	if err == nil {
		going = p.onItsWay()
	}
	if going != "" {
		seen <- view{} // Chromium answers nothing about a page on its way to an address that hasn't answered
	} else if err == nil {
		err = p.do(ctx, func(ctx context.Context) error {
			var v view
			var err error
			defer func() { seen <- v }()
			// Whatever stopped an earlier call, a password it typed is gone before the page is read.
			v.unemptied = p.emptyTyped(ctx) != nil
			if shot {
				v.picture, v.secret, err = p.picture(ctx, &b.hidden)
			} else {
				v.body, err = p.read(ctx, offset)
			}
			return err
		})
	}
	if errors.Is(err, context.DeadlineExceeded) { // which step took the time, counted from the start of the answer
		p.logger.Warn("a page's answer ran out of time", "tabs", tabs, "settled", settled, "saved", saved, "read", time.Since(began))
	}
	var v view
	if err == nil {
		v = <-seen
		v.still = <-still
	}
	asked := errors.Is(err, errAsked)
	var opened []*webPage
	refused := 0
	if !asked {
		opened, refused = b.adopt(ctx, p)
	}
	opened, refused = append(early, opened...), refused+over
	b.mu.Lock()
	root, alive := b.root, b.pages[p.name] == p
	b.mu.Unlock()
	if root != nil {
		go b.keepSessions(root)
	}
	p.mu.Lock()
	lines := p.told
	p.told = nil
	p.mu.Unlock()
	asker, d := p.asking()
	quiet := len(lines)+len(saves)+len(opened)+refused == 0
	lines = append(lines, saves...)
	if said != "" {
		lines = append([]string{said}, lines...)
	}
	for _, q := range opened {
		lines = append(lines, fmt.Sprintf("The page opened another, now page %s: read it with browser_look.", q.name))
	}
	if refused > 0 {
		lines = append(lines, fmt.Sprintf("The page opened another, which was closed: %d pages are open, the most at once.", maxPages))
	}
	waits := p.record.unanswered()
	nothing := was != "" && quiet && v.body == was
	if !nothing || err != nil { // then only the page's own site: something always waits for an ad or a counter
		waits = sameSite(waits, p.address())
	}
	waiting, trouble := p.record.stillWaiting(waits), ""
	switch {
	case asked && d != nil:
		lines = append(lines, asks(asker, d))
	case !alive:
		lines = append(lines, "Page "+p.name+" closed itself.")
	case err != nil:
		r := b.problem(p, err)
		return tools.Failf("%s", strings.TrimSpace(strings.Join(lines, "\n")+"\n"+r.Content[0]["text"].(string)))
	case going != "":
		lines = append(lines, fmt.Sprintf("The page is on its way to %s, which hasn't answered yet, so there is nothing to read. Look again in a moment.", clip(going, 2_000)))
	case v.secret:
		lines = append(lines, noPicture+". Read it as text (browser_look without screenshot).")
	case v.unemptied:
		lines = append(lines, "Latchkey couldn't empty the field it typed into; the next call to this page tries again.")
	case v.still:
		lines = append(lines, "The page was still loading or changing when this was read.")
	case nothing && waiting != "":
		lines = append(lines, "Nothing on the page changed after the click so far.")
	case nothing:
		trouble = agentproto.TroubleNothingChanged
		lines = append(lines, "Nothing on the page changed after the click: the page may not have taken it. Try key Enter or Space in it, or a script that sends the events the page listens for, before giving up.")
	}
	if waiting != "" && !asked && alive && going == "" {
		lines = append(lines, waiting+" Look again in a moment.")
	}
	if offset == 0 && !shot && v.body != "" {
		p.mu.Lock()
		same := said != "" && v.body == p.latest
		p.latest = v.body
		p.mu.Unlock()
		if same {
			name, _, _ := strings.Cut(v.body, "\n")
			v.body = name + "\nIt is as the last answer that showed it had it; browser_look shows it again."
		}
	}
	head := strings.Join(lines, "\n")
	if v.picture != nil {
		r := tools.Image(v.picture, "image/jpeg")
		r.Content = append([]tools.Content{{"type": "text", "text": strings.TrimSpace(head + "\nPage " + p.name + ", as it looks now.")}}, r.Content...)
		r.Trouble = trouble
		return r
	}
	if head != "" && v.body != "" {
		head += "\n\n"
	}
	r := tools.Text(head + v.body)
	r.Trouble = trouble
	return r
}
