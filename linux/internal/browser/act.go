package browser

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/chromedp/cdproto/input"
	"github.com/chromedp/chromedp"
	"github.com/chromedp/chromedp/kb"
)

// spot is what page.js's locate says of an element.
type spot struct {
	Found        bool    `json:"found"`
	Tag          string  `json:"tag"`
	Type         string  `json:"type"`
	Editable     bool    `json:"editable"`
	Disabled     bool    `json:"disabled"`
	Autocomplete string  `json:"autocomplete"`
	Length       int     `json:"length"`
	Shown        bool    `json:"shown"`
	Over         string  `json:"over"`
	X            float64 `json:"x"`
	Y            float64 `json:"y"`
}

// what names the element in an answer.
func (s spot) what() string {
	if s.Type != "" {
		return s.Type + " field"
	}
	return s.Tag
}

// plainFields are the kinds of input a keyboard fills with text; the others (a date, a colour) are
// set, as a person sets them with a picker.
var plainFields = map[string]bool{"text": true, "search": true, "email": true, "password": true, "tel": true, "url": true, "number": true}

var pressed = map[string]bool{"button": true, "submit": true, "reset": true, "image": true, "checkbox": true, "radio": true, "file": true, "hidden": true}

var errGone = errors.New("is gone from the page. Read the page again for current references")

// at finds the element, scrolls it into view and gives its middle in the page's view.
func (p *webPage) at(ctx context.Context, ref string) (*frame, string, spot, error) {
	var s spot
	f, inner, err := p.find(ctx, ref)
	if err != nil {
		return nil, "", s, err
	}
	// The frame first: scrolling it moves everything in it.
	if _, _, err := f.offset(ctx); err != nil {
		return nil, "", s, err
	}
	if err := f.call(ctx, &s, "locate", inner); err != nil {
		return nil, "", s, err
	}
	if !s.Found {
		return nil, "", s, fmt.Errorf("%s %w", ref, errGone)
	}
	x, y, err := f.offset(ctx) // again: showing the element may have scrolled the page around the frame
	s.X, s.Y = s.X+x, s.Y+y
	return f, inner, s, err
}

func (p *webPage) mouse(ctx context.Context, kind input.DispatchMouseEventType, x, y float64, opts ...chromedp.MouseOption) error {
	c, cancel := within(p.ctx, ctx)
	defer cancel()
	return chromedp.Do(c, chromedp.MouseEvent(kind, x, y, opts...))
}

// press clicks the spot, keeping the button down for hold. Whatever cuts it short, the button is let go.
func (p *webPage) press(ctx context.Context, s spot, hold time.Duration) error {
	if err := p.mouse(ctx, chromedp.MouseMoved, s.X, s.Y); err != nil {
		return err
	}
	p.setPressed(true) // before the page knows: one that answers a press with a question ends this call
	err := p.mouse(ctx, chromedp.MousePressed, s.X, s.Y, chromedp.ButtonLeft, chromedp.ClickCount(1))
	if err == nil && hold > 0 {
		select {
		case <-time.After(hold):
		case <-ctx.Done():
			err = ctx.Err()
		}
	}
	if err == nil {
		err = p.mouse(ctx, chromedp.MouseReleased, s.X, s.Y, chromedp.ButtonLeft, chromedp.ClickCount(1))
	}
	if err != nil {
		p.letGo(ctx)
		return err
	}
	p.setPressed(false)
	return nil
}

func (p *webPage) setPressed(down bool) {
	p.mu.Lock()
	p.pressed = down
	p.mu.Unlock()
}

// letGo lets go of a mouse button an earlier press left down, away from the element, so that it takes
// no click for it, as on the Mac. While the page asks something it takes no mouse: the button then goes
// once Claude has answered. A release already on its way when the question came reaches the page then too: it may
// see two, which does nothing, where none would leave the button down.
func (p *webPage) letGo(ctx context.Context) {
	p.mu.Lock()
	now := p.pressed && p.dialog == nil
	p.mu.Unlock()
	if !now {
		return
	}
	free, cancel := context.WithTimeout(context.WithoutCancel(ctx), 2*time.Second)
	defer cancel()
	if p.mouse(free, chromedp.MouseReleased, -10, -10, chromedp.ButtonLeft, chromedp.ClickCount(1)) == nil {
		p.setPressed(false)
	}
}

// click presses the element's middle, as a mouse does: on whatever is drawn there.
func (p *webPage) click(ctx context.Context, ref string, hold time.Duration) (string, error) {
	_, _, s, err := p.at(ctx, ref)
	if err != nil {
		return "", err
	}
	if !s.Shown {
		return "", fmt.Errorf("%s (%s) isn't shown on the page, so there is nothing to click", ref, s.what())
	}
	if err := p.press(ctx, s, hold); err != nil {
		return "", err
	}
	if hold > 0 {
		return fmt.Sprintf("Held %s for %d s.", ref, int(hold.Seconds())) + over(s, ref), nil
	}
	return "Clicked " + ref + "." + over(s, ref), nil
}

func over(s spot, ref string) string {
	if s.Over == "" {
		return ""
	}
	return fmt.Sprintf(" Something else was drawn over %s and got the click: %q.", ref, s.Over)
}

func (p *webPage) hover(ctx context.Context, ref string) (string, error) {
	_, _, s, err := p.at(ctx, ref)
	if err != nil {
		return "", err
	}
	if !s.Shown {
		return "", fmt.Errorf("%s (%s) isn't shown on the page", ref, s.what())
	}
	return "The mouse is over " + ref + ".", p.mouse(ctx, chromedp.MouseMoved, s.X, s.Y)
}

// typeText fills a field: clicks it, selects what it holds and types over it.
func (p *webPage) typeText(ctx context.Context, ref, text string, submit bool) (string, error) {
	f, inner, s, err := p.at(ctx, ref)
	if err != nil {
		return "", err
	}
	switch {
	case s.Tag == "select":
		return p.choose(ctx, ref, []string{text})
	case s.Tag == "input" && pressed[s.Type], s.Tag != "input" && s.Tag != "textarea" && !s.Editable:
		return "", fmt.Errorf("%s isn't a field to type in (it is a %s)", ref, s.what())
	case s.Disabled:
		return "", fmt.Errorf("%s can't be changed now: the page has it turned off", ref)
	case s.Tag == "input" && !plainFields[s.Type]:
		var now string
		if err := f.call(ctx, &now, "setValue", inner, text); err != nil {
			return "", err
		}
		return fmt.Sprintf("Set %s (a %s); it now holds %q.", ref, s.what(), oneLine(now, 200)), nil
	case s.Tag == "input" && strings.ContainsAny(text, "\r\n"):
		return "", fmt.Errorf("%s takes one line, and the text has line breaks, so nothing was typed", ref)
	}
	if err := p.fill(ctx, f, inner, s, text); err != nil {
		return "", err
	}
	said := "Typed into " + ref + "."
	if submit {
		if err := p.keys(ctx, []keyPress{{key: kb.Enter}}); err != nil {
			return "", err
		}
		said += " Pressed Enter."
	}
	return said, nil
}

// errKeyboard: typing would go somewhere else.
var errKeyboard = errors.New("the page gave the keyboard to something else, so nothing was typed")

// fill replaces what a field holds.
func (p *webPage) fill(ctx context.Context, f *frame, inner string, s spot, text string) error {
	if s.Shown && s.Over == "" {
		if err := p.press(ctx, s, 0); err != nil {
			return err
		}
	}
	if err := f.takeKeyboard(ctx, "focusAll", inner); err != nil {
		return err
	}
	if text == "" {
		return p.keys(ctx, []keyPress{{key: kb.Delete}})
	}
	return p.write(ctx, f, inner, text)
}

// takeKeyboard puts the keyboard in an element. A frame in another process learns that it has it a
// moment later, so it is asked for up to half a second.
func (f *frame) takeKeyboard(ctx context.Context, op, inner string) error {
	for range 10 {
		var focused bool
		if err := f.call(ctx, &focused, op, inner); err != nil {
			return err
		}
		if focused {
			return nil
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(50 * time.Millisecond):
		}
	}
	return errKeyboard
}

// typedByKey is the longest text typed key by key; the rest of a longer one goes in at once, as a
// paste does, so it fits the call's time.
const typedByKey = 300

// write types into the element that has the keyboard, and stops when the page moves the keyboard
// away: it would type the rest into something Claude didn't name.
func (p *webPage) write(ctx context.Context, f *frame, inner, text string) error {
	c, cancel := within(p.ctx, ctx)
	defer cancel()
	for i, r := range []rune(text) {
		var held bool
		if err := f.call(ctx, &held, "holds", inner); err != nil {
			return err
		}
		if !held {
			return fmt.Errorf("the page gave the keyboard to something else after %d characters, so the typing stopped there", i)
		}
		if i == typedByKey {
			_, err := chromedp.Call(c, input.InsertText, input.InsertTextParams{Text: string([]rune(text)[i:])})
			return err
		}
		var err error
		if _, known := kb.Keys[r]; known || r == '\n' {
			if r == '\n' {
				r = '\r'
			}
			err = chromedp.Do(c, chromedp.KeyEvent(string(r)))
		} else {
			_, err = chromedp.Call(c, input.InsertText, input.InsertTextParams{Text: string(r)})
		}
		if err != nil {
			return err
		}
	}
	return nil
}

func (p *webPage) choose(ctx context.Context, ref string, options []string) (string, error) {
	f, inner, err := p.find(ctx, ref)
	if err != nil {
		return "", err
	}
	var res struct {
		Error   string   `json:"error"`
		Option  string   `json:"option"`
		Options []string `json:"options"`
		Chosen  []string `json:"chosen"`
	}
	if err := f.call(ctx, &res, "choose", inner, options); err != nil {
		return "", err
	}
	switch res.Error {
	case "":
		return fmt.Sprintf("Chose %q in %s.", res.Chosen, ref), nil
	case "missing":
		return "", fmt.Errorf("%s is gone from the page. Read the page again for current references", ref)
	case "not a list":
		return "", fmt.Errorf("%s isn't a list of the browser's own. Click it, then click the option", ref)
	case "one only":
		return "", fmt.Errorf("%s takes one option, not %d", ref, len(options))
	}
	return "", fmt.Errorf("%s has no option %q that can be chosen. It has: %s", ref, res.Option, clip(strings.Join(res.Options, "; "), 2_000))
}

func (p *webPage) scroll(ctx context.Context, ref, direction string, amount int) (string, error) {
	f, inner := p.main(), ""
	if ref != "" {
		var err error
		if f, inner, err = p.find(ctx, ref); err != nil {
			return "", err
		}
	}
	var ok bool
	if err := f.call(ctx, &ok, "scroll", inner, direction, amount); err != nil {
		return "", err
	}
	if !ok {
		return "", fmt.Errorf("%s is gone from the page. Read the page again for current references", ref)
	}
	return "Scrolled " + direction + ".", nil
}

type keyPress struct {
	key  string
	mods []chromedp.Modifier
}

var keyNames = map[string]string{
	"enter": kb.Enter, "return": kb.Enter, "tab": kb.Tab, "escape": kb.Escape, "esc": kb.Escape,
	"backspace": kb.Backspace, "delete": kb.Delete, "space": " ", "home": kb.Home, "end": kb.End,
	"arrowdown": kb.ArrowDown, "down": kb.ArrowDown, "arrowup": kb.ArrowUp, "up": kb.ArrowUp,
	"arrowleft": kb.ArrowLeft, "left": kb.ArrowLeft, "arrowright": kb.ArrowRight, "right": kb.ArrowRight,
	"pagedown": kb.PageDown, "pageup": kb.PageUp,
}

// cmd is Control here, as on every Linux browser.
var modNames = map[string]chromedp.Modifier{
	"cmd": chromedp.ModifierCtrl, "command": chromedp.ModifierCtrl, "meta": chromedp.ModifierCtrl,
	"ctrl": chromedp.ModifierCtrl, "control": chromedp.ModifierCtrl,
	"alt": chromedp.ModifierAlt, "option": chromedp.ModifierAlt, "shift": chromedp.ModifierShift,
}

// parseKeys reads keys like "Tab Tab", "Enter", "cmd+a".
func parseKeys(s string) ([]keyPress, error) {
	var out []keyPress
	for _, word := range strings.Fields(s) {
		parts := []string{word}
		if len(word) > 1 {
			parts = strings.Split(word, "+")
		}
		var k keyPress
		for _, m := range parts[:len(parts)-1] {
			mod, ok := modNames[strings.ToLower(m)]
			if !ok {
				return nil, fmt.Errorf("%q isn't a key: %q is none of cmd, ctrl, alt, shift", word, m)
			}
			k.mods = append(k.mods, mod)
		}
		last := parts[len(parts)-1]
		if name, ok := keyNames[strings.ToLower(last)]; ok {
			k.key = name
		} else if r := []rune(last); len(r) == 1 && kb.Keys[r[0]] != nil {
			k.key = last
		} else {
			return nil, fmt.Errorf("%q isn't a key. Keys are like Enter, Tab, Escape, ArrowDown, a, cmd+a, several apart by spaces", word)
		}
		out = append(out, k)
	}
	if len(out) == 0 {
		return nil, errors.New("key needs keys, like \"Enter\" or \"Tab Tab\"")
	}
	if len(out) > 100 {
		return nil, fmt.Errorf("%d keys at once are too many; the most is 100", len(out))
	}
	return out, nil
}

func (p *webPage) keys(ctx context.Context, keys []keyPress) error {
	c, cancel := within(p.ctx, ctx)
	defer cancel()
	for _, k := range keys {
		if err := chromedp.Do(c, chromedp.KeyEvent(k.key, chromedp.KeyModifiers(k.mods...))); err != nil {
			return err
		}
	}
	return nil
}

// focus puts the keyboard in an element for the key action.
func (p *webPage) focus(ctx context.Context, ref string) error {
	f, inner, _, err := p.at(ctx, ref)
	if err != nil {
		return err
	}
	if err := f.takeKeyboard(ctx, "focus", inner); err != nil {
		if errors.Is(err, errKeyboard) {
			return fmt.Errorf("%s doesn't take the keyboard, so no key was pressed", ref)
		}
		return err
	}
	return nil
}

// answerDialog gives Claude's answer to the dialog that waits.
func (p *webPage) answerDialog(ctx context.Context, a answer) (string, error) {
	p.mu.Lock()
	d := p.dialog
	p.dialog = nil
	p.mu.Unlock()
	if d == nil {
		return "", errors.New("no dialog is waiting on this page")
	}
	p.reply(a)
	p.letGo(ctx)
	return fmt.Sprintf("Answered %s to %q.", a, oneLine(d.message, 500)), nil
}

// inAdvance keeps Claude's answer for a dialog the next action brings up.
func (p *webPage) inAdvance(a *answer) {
	p.mu.Lock()
	p.advance, p.until = a, time.Time{}
	p.mu.Unlock()
}

// advanceEnds lets the answer hold 5 seconds past the action: pages ask after a request, too.
func (p *webPage) advanceEnds() {
	p.mu.Lock()
	p.until = time.Now().Add(5 * time.Second)
	p.mu.Unlock()
}
