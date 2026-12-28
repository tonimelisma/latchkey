package browser

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/chromedp/cdproto/dom"
	"github.com/chromedp/cdproto/input"
	"github.com/chromedp/cdproto/runtime"
	"github.com/chromedp/chromedp"
)

// upload gives files to a file field, as its own picker would, or drops them on the element, as a
// person's mouse would.
func (p *webPage) upload(ctx context.Context, ref string, paths []string) (string, error) {
	f, inner, s, err := p.at(ctx, ref)
	if err != nil {
		return "", err
	}
	names := make([]string, len(paths))
	for i, path := range paths {
		names[i] = filepath.Base(path)
	}
	list := oneLine(strings.Join(names, ", "), 500)
	if s.Tag == "input" && s.Type == "file" {
		if s.Disabled {
			return "", fmt.Errorf("%s can't be changed now: the page has it turned off", ref)
		}
		if err := f.attach(ctx, inner, paths); err != nil {
			return "", err
		}
		return fmt.Sprintf("Attached %s to %s. Nothing is sent until the page sends it.", list, ref), nil
	}
	if !s.Shown {
		return "", fmt.Errorf("%s (%s) isn't a file field, and isn't shown on the page, so nothing can be dropped on it", ref, s.what())
	}
	c, cancel := within(p.ctx, ctx)
	defer cancel()
	data := &input.DragData{Items: []*input.DragDataItem{}, Files: paths, DragOperationsMask: 1}
	for _, kind := range []input.DispatchDragEventType{input.DispatchDragEventTypeDragEnter, input.DispatchDragEventTypeDragOver, input.DispatchDragEventTypeDrop} {
		if _, err := chromedp.Call(c, input.DispatchDragEvent, input.DispatchDragEventParams{Type: kind, X: s.X, Y: s.Y, Data: data}); err != nil {
			return "", err
		}
	}
	return fmt.Sprintf("Dropped %s on %s (a %s, not a file field).%s The page shows whether it took them.", list, ref, s.what(), over(s, ref)), nil
}

// attach sets a file field's files.
func (f *frame) attach(ctx context.Context, inner string, paths []string) error {
	c, cancel := within(f.session, ctx)
	defer cancel()
	world, err := f.world(c)
	if err != nil {
		return err
	}
	field, err := f.object(c, world, "element", inner)
	if err != nil {
		return err
	}
	if field == "" {
		return errors.New("the field " + errGone.Error())
	}
	_, err = chromedp.Call(c, dom.SetFileInputFiles, dom.SetFileInputFilesParams{Files: paths, ObjectID: field})
	return err
}

// object is Chromium's handle on the element page.js answers with; empty when there is none.
func (f *frame) object(c context.Context, world runtime.ExecutionContextID, op string, args ...string) (runtime.RemoteObjectID, error) {
	params, err := json.Marshal(append([]string{}, args...))
	if err != nil {
		return "", err
	}
	res, err := chromedp.Call(c, runtime.Evaluate, runtime.EvaluateParams{
		Expression: strings.TrimSpace(pageScript) + "(" + strconv.Quote(op) + ", " + string(params) + ")",
		ContextID:  world, Silent: ptr(true),
	})
	if err != nil {
		return "", err
	}
	if res.ExceptionDetails != nil {
		return "", fmt.Errorf("Latchkey's page script failed (%s): %s", op, oneLine(res.ExceptionDetails.Text, 300)) //nolint:staticcheck // a name
	}
	if res.Result == nil {
		return "", nil
	}
	return res.Result.ObjectID, nil
}
