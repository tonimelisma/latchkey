package browser

import (
	"context"
	"errors"
	"slices"

	"github.com/chromedp/cdproto/cdp"
	"github.com/chromedp/cdproto/dom"
	"github.com/chromedp/cdproto/runtime"
	"github.com/chromedp/chromedp"
)

// maxClosed is the most closed shadow roots looked into in one page.
const maxClosed = 200

// openClosed hands page.js the closed shadow roots of the frames. A page draws controls in them that a
// person sees and presses, but no script can find them, Latchkey's own neither: only Chromium tells of them.
// unread: there may be more, as the document is longer than Latchkey takes in (maxMessage) or has over maxClosed.
func openClosed(ctx context.Context, frames []*frame) (unread bool, err error) {
	reads := map[cdp.FrameID]*frame{}
	for _, f := range frames {
		reads[f.id] = f
	}
	var errs []error
	asked := map[context.Context]bool{}
	for _, f := range frames {
		if asked[f.session] { // the frames in one process come together
			continue
		}
		asked[f.session] = true
		more, err := f.closedIn(ctx, reads)
		unread = unread || more
		if err != nil {
			errs = append(errs, err)
		}
	}
	return unread, errors.Join(errs...)
}

func (f *frame) closedIn(ctx context.Context, reads map[cdp.FrameID]*frame) (unread bool, err error) {
	c, cancel := within(f.session, ctx)
	defer cancel()
	doc, err := chromedp.Call(c, dom.GetDocument, dom.GetDocumentParams{Depth: ptr(int64(-1)), Pierce: ptr(true)})
	if err != nil {
		return tooLong(err), err
	}
	roots := map[*frame][]cdp.BackendNodeID{}
	found := 0
	var visit func(n *cdp.Node, by *frame)
	visit = func(n *cdp.Node, by *frame) {
		if n == nil {
			return
		}
		for _, r := range n.ShadowRoots {
			if r.ShadowRootType == cdp.ShadowRootTypeClosed {
				if found++; found <= maxClosed {
					roots[by] = append(roots[by], r.BackendNodeID)
				}
			}
			visit(r, by)
		}
		for _, k := range n.Children {
			visit(k, by)
		}
		if n.ContentDocument != nil {
			inner := by // a frame its page can read is read with it
			if own := reads[n.FrameID]; own != nil {
				inner = own
			}
			visit(n.ContentDocument, inner)
		}
	}
	visit(doc.Root, f)
	var errs []error
	for by, ids := range roots {
		world, err := by.world(c)
		if err != nil {
			errs = append(errs, err)
			continue
		}
		for _, id := range ids {
			errs = append(errs, handOver(c, world, id))
		}
	}
	return found > maxClosed, errors.Join(errs...)
}

func handOver(c context.Context, world runtime.ExecutionContextID, root cdp.BackendNodeID) error {
	node, err := chromedp.Call(c, dom.ResolveNode, dom.ResolveNodeParams{BackendNodeID: root, ExecutionContextID: world})
	if err != nil {
		return err
	}
	_, err = chromedp.Call(c, runtime.CallFunctionOn, runtime.CallFunctionOnParams{
		FunctionDeclaration: `function () { (window.__lkClosed || (window.__lkClosed = new WeakMap())).set(this.host, this); }`,
		ObjectID:            node.Object.ObjectID, Silent: ptr(true),
	})
	_, _ = chromedp.Call(c, runtime.ReleaseObject, runtime.ReleaseObjectParams{ObjectID: node.Object.ObjectID})
	return err
}

// inside reports whether the keyboard is in the frame's document or one it can read, not in another site's frame in it.
// Chromium is asked for closed parts of what has the keyboard each time: the page can have made them since it was read.
func (f *frame) inside(ctx context.Context) (bool, error) {
	c, cancel := within(f.session, ctx)
	defer cancel()
	world, err := f.world(c)
	if err != nil {
		return false, err
	}
	seen := map[cdp.BackendNodeID]bool{}
	for len(seen) < maxClosed {
		id, err := f.object(c, world, "focused")
		if err != nil || id == "" {
			return false, err
		}
		node, err := chromedp.Call(c, dom.DescribeNode, dom.DescribeNodeParams{ObjectID: id})
		_, _ = chromedp.Call(c, runtime.ReleaseObject, runtime.ReleaseObjectParams{ObjectID: id})
		if err != nil {
			return false, err
		}
		if node.Node.FrameID != "" {
			return false, nil // it shows a page that page.js can't read, whatever kind of element it is
		}
		i := slices.IndexFunc(node.Node.ShadowRoots, func(r *cdp.Node) bool { return r.ShadowRootType == cdp.ShadowRootTypeClosed })
		if i < 0 {
			return true, nil
		}
		root := node.Node.ShadowRoots[i].BackendNodeID
		if seen[root] {
			return true, nil // looked into: the element itself has the keyboard
		}
		seen[root] = true
		if err := handOver(c, world, root); err != nil {
			return false, err
		}
	}
	return false, errors.New("the keyboard is too many closed parts deep to follow")
}
