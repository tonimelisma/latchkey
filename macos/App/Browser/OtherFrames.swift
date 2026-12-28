import WebKit

/// Other sites' frames in a page of Latchkey's own browser (spec 005 FR-496 to FR-498; ADR 0211).
/// A page's own scripts can't read a frame of another site, and a frame in a closed shadow root
/// can't even be found from the page (problem reports 2026-11-29). WebKit itself can: every frame
/// is in its frame tree, a script of
/// Latchkey's can run in any of them, and a world of Latchkey's can be let into closed shadow
/// roots. Nothing is written into such a frame's page: the references live in that world only
/// (a site's check may watch its own markup), and the frame's place on the page is found in its
/// parent, then checked with WebKit's own pointer before a click.
@MainActor
enum OtherFrames {
    /// Latchkey's world for other sites' frames, which sees inside closed shadow roots, as
    /// Safari's own autofill world does (`_WKContentWorldConfiguration`, WebKit's; no public
    /// name). Without it (a WebKit that lacks it) the world is an ordinary one, and a frame or
    /// control in a closed shadow root isn't found.
    static let world = seeing("latchkey-frames")

    /// A world of Latchkey's own that sees inside closed shadow roots, where WebKit can.
    static func seeing(_ name: String) -> WKContentWorld {
        guard let config = NSClassFromString("_WKContentWorldConfiguration") as? NSObject.Type,
            config.instancesRespond(to: Selector(("setAllowAccessToClosedShadowRoots:"))),
            config.instancesRespond(to: Selector(("setName:"))),
            let make = class_getClassMethod(WKContentWorld.self, Selector(("_worldWithConfiguration:")))
        else { return .world(name: name) }
        let c = config.init()
        c.setValue(name, forKey: "name")
        c.setValue(true, forKey: "allowAccessToClosedShadowRoots")
        typealias Make = @convention(c) (AnyObject, Selector, AnyObject) -> Unmanaged<WKContentWorld>
        let selector = Selector(("_worldWithConfiguration:"))
        return unsafeBitCast(method_getImplementation(make), to: Make.self)(WKContentWorld.self, selector, c)
            .takeUnretainedValue()
    }

    /// Whether WebKit lets the world into closed shadow roots (for the report's drawing part).
    static var seesClosedShadowRoots: Bool {
        (NSClassFromString("_WKContentWorldConfiguration") as? NSObject.Type)?
            .instancesRespond(to: Selector(("setAllowAccessToClosedShadowRoots:"))) == true
    }

    /// In every frame, in this world, before the page's own scripts: where the last pointer move
    /// that WebKit itself delivered (trusted) reached the frame, in its own coordinates. Read
    /// before a click, so the click is made only where WebKit's hit testing put the pointer into
    /// that very frame at that very point (FR-497). The page can't stop it: it is the first
    /// listener on the window while capturing, in a world the page can't reach.
    /// And where the last trusted press (mousedown) reached the frame, checked after a click
    /// (the page could put something over the frame between the check and the press). Globals
    /// are read only as the window's own properties: an element named like one (`<form
    /// id="__lkFrame">`) is visible to every world, and must read as nothing.
    static let moveRecorder = """
        (function () {
          if (Object.prototype.hasOwnProperty.call(window, '__lkMoveRecorder')) return;
          window.__lkMoveRecorder = true;
          window.addEventListener('mousemove', function (ev) {
            if (ev.isTrusted) window.__lkLastMove = { x: ev.clientX, y: ev.clientY };
          }, true);
          window.addEventListener('mousedown', function (ev) {
            if (ev.isTrusted) window.__lkLastDown = { x: ev.clientX, y: ev.clientY, at: Date.now() };
          }, true);
        })();
        """

    static var moveScript: WKUserScript {
        WKUserScript(source: moveRecorder, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)
    }

    /// For a hold on an element of the page itself or of a frame of its site (FR-478a), run in the
    /// page: which of those documents took the last press, as `moveRecorder` saw it there ("page",
    /// "frame", or "none": another site's frame, also one in a closed shadow root or an object).
    /// `forgetPress` goes before the press: only a later one counts.
    static let forgetPress = "window.__lkPressAfter = Date.now(); window.__lkTook = null; 'ok'"
    static let tookPress = pressed(
        """
        for (var i = 0; i < ws.length; i++) {
          var down = Object.prototype.hasOwnProperty.call(ws[i], '__lkLastDown') ? ws[i].__lkLastDown : null;
          if (!down || !(down.at >= window.__lkPressAfter)) continue;
          window.__lkTook = { window: ws[i], document: ws[i].document };
          return i ? 'frame' : 'page';
        }
        return 'none';
        """)
    /// Whether the document that took it still shows ("there"): a frame that went elsewhere has
    /// another, or one this can't read, and one taken off the page shows none. Asked of the window
    /// and through the property's own getter: the page's elements can hide a document's properties.
    static let tookIsThere =
        """
        (function () {
          try {
            var t = window.__lkTook, view = Object.getOwnPropertyDescriptor(Document.prototype, 'defaultView').get;
            return t && t.window.document === t.document && view.call(t.document) ? 'there' : 'gone';
          } catch (x) { return 'gone'; }
        })()
        """

    private static func pressed(_ body: String) -> String {
        // nosemgrep: latchkey-page-script-literal -- the fixed `deep` and Latchkey's own fixed text only.
        """
        (function () {
          \(PageScripts.deep)
          var ws = [window];
          __lkAll('iframe, frame').forEach(function (f) {
            try { if (f.contentDocument && f.contentWindow) ws.push(f.contentWindow); } catch (x) {}
          });
          \(body)
        })()
        """
    }

    static let forgetMove = "window.__lkLastMove = null; window.__lkLastDown = null; 'ok'"

    /// Where the last trusted move (`which` "move") or press ("down") reached this frame, and
    /// whether what the frame shows there is the element `ref` names (through closed shadow
    /// roots): the frame took the pointer at that very element, not only somewhere in it.
    static func reached(_ ref: String, which: String) -> String {
        // nosemgrep: latchkey-page-script-literal -- splices in literal(ref) and literal(which) only.
        """
        (function (ref, which) {
          function own(k) { return Object.prototype.hasOwnProperty.call(window, k) ? window[k] : null; }
          var p = own(which === 'down' ? '__lkLastDown' : '__lkLastMove'), S = own('__lkFrame');
          if (!p) return JSON.stringify(null);
          var e = S && S.refs ? S.refs[ref] : null;
          var hit = document.elementFromPoint(p.x, p.y);
          while (hit && hit.shadowRoot) { var inner = hit.shadowRoot.elementFromPoint(p.x, p.y); if (!inner || inner === hit) break; hit = inner; }
          var inside = false;
          for (var n = hit; n && e && e.isConnected; n = n.parentNode || n.host) if (n === e) { inside = true; break; }
          return JSON.stringify({ x: p.x, y: p.y, inside: inside });
        })(\(PageScripts.literal(ref)), \(PageScripts.literal(which)))
        """
    }

    struct Reached: Decodable {
        var x: Double
        var y: Double
        var inside: Bool
    }

    /// Whether `r` is the element's point (within 1.5 points) and on the element.
    static func at(_ r: Reached?, _ x: Double, _ y: Double) -> Bool {
        guard let r else { return false }
        return r.inside && abs(r.x - x) <= 1.5 && abs(r.y - y) <= 1.5
    }

    // MARK: the frame tree

    /// A frame of the page as WebKit has it: its info (to run a script in it), WebKit's lasting
    /// number for it, and its parent's place in the list (nil: the page itself).
    struct Frame {
        let info: WKFrameInfo
        let id: UInt64
        let parent: Int?
    }

    /// The page's frames, the page first and each frame after its parent; nil when WebKit didn't
    /// answer within `within` or has no frame tree to give (`_frames:`, WebKit's; no public name).
    static func tree(of view: WKWebView, within: Duration = .seconds(2)) async -> [Frame]? {
        let selector = Selector(("_frames:"))
        guard view.responds(to: selector) else { return nil }
        final class Box: @unchecked Sendable { var frames: [Frame]? }
        let got: Box? = await Deadline.first(within: within) { @MainActor @Sendable in
            await withCheckedContinuation { (c: CheckedContinuation<Box?, Never>) in
                let block: @convention(block) (AnyObject?) -> Void = { root in
                    let box = Box()
                    if let root {
                        var out: [Frame] = []
                        func walk(_ node: AnyObject, parent: Int?) {
                            // WebKit's own names, asked before they are used: a WebKit without
                            // them gives no frames rather than an exception.
                            guard let o = node as? NSObject, o.responds(to: Selector(("info"))),
                                o.responds(to: Selector(("childFrames"))),
                                let info = o.value(forKey: "info") as? WKFrameInfo
                            else { return }
                            out.append(Frame(info: info, id: Self.id(info), parent: parent))
                            let me = out.count - 1
                            for child in (o.value(forKey: "childFrames") as? [AnyObject]) ?? [] {
                                walk(child, parent: me)
                            }
                        }
                        walk(root, parent: nil)
                        box.frames = out
                    }
                    c.resume(returning: box)
                }
                _ = view.perform(selector, with: block)
            }
        }
        return got?.frames
    }

    /// WebKit's lasting number for a frame (`_handle.frameID`); 0 when it gives none.
    nonisolated static func id(_ info: WKFrameInfo) -> UInt64 {
        let handle = Selector(("_handle"))
        guard info.responds(to: handle), let h = info.perform(handle)?.takeUnretainedValue() as? NSObject,
            h.responds(to: Selector(("frameID"))), let n = h.value(forKey: "frameID") as? NSNumber
        else { return 0 }
        return n.uint64Value
    }

    /// A frame's origin as a page's script writes it (`URL.origin`): no port when it is the
    /// scheme's own (WebKit says 0 then).
    static func origin(_ o: WKSecurityOrigin) -> String {
        let base = "\(o.protocol.lowercased())://\(o.host.lowercased())"
        return o.port == 0 ? base : base + ":\(o.port)"
    }

    /// The frames the page's own reading can't reach (`PageScripts.deep` reads into frames of the
    /// page's own origin only, each from its parent): a frame of another origin, and every frame
    /// inside one. In the tree's order, at most `most`.
    static func unreached(_ frames: [Frame], most: Int = 10) -> [Int] {
        guard let page = frames.first else { return [] }
        let home = origin(page.info.securityOrigin)
        var reached = [Bool](repeating: false, count: frames.count)
        reached[0] = true
        var out: [Int] = []
        for i in frames.indices.dropFirst() {
            let parentReached = frames[i].parent.map { reached[$0] } ?? false
            reached[i] = parentReached && origin(frames[i].info.securityOrigin) == home
            if !reached[i], out.count < most { out.append(i) }
        }
        return out
    }

    // MARK: references

    /// A reference of an element in another site's frame: "f" with the frame's number in this
    /// page, then "e" and the element's (like "f1e3"); the page's own are "e3".
    nonisolated static func frameNumber(_ ref: String) -> Int? {
        guard ref.hasPrefix("f"), let e = ref.firstIndex(of: "e"), e > ref.index(after: ref.startIndex),
            let n = Int(ref[ref.index(after: ref.startIndex)..<e]),
            Int(ref[ref.index(after: e)...]) != nil
        else { return nil }
        return n
    }

    // MARK: scripts

    /// The frame's controls Claude can act on, as `PageScripts.read` lists the page's, and its
    /// text, in this world. References are kept in the world only (never an attribute in the
    /// frame's page), and a new page in the frame starts at `start`, so an old reference never
    /// names an element of the new page. Fields that hold a secret say only "(hidden)" (FR-410).
    static func list(prefix: String, start: Int, most: Int = 40) -> String {
        // nosemgrep: latchkey-page-script-literal -- splices in literal(prefix) and two Ints only.
        """
        (function (prefix, start, most) {
          var S = Object.prototype.hasOwnProperty.call(window, '__lkFrame') ? window.__lkFrame : null;
          if (!S || S.prefix !== prefix) S = window.__lkFrame = { prefix: prefix, next: start, refs: {}, of: new WeakMap() };
          var sel = 'a[href], button, input:not([type=hidden]), textarea, select, summary, [role=button], [role=link], [role=tab], [role=menuitem], [role=checkbox], [role=option], [contenteditable=true], [role=combobox], [role=radio], [role=switch]';
          var found = [], texts = [], roots = 0;
          (function walk(root) {
            if (++roots > 200) return;
            var all = root.querySelectorAll('*');
            for (var j = 0; j < all.length; j++) {
              var x = all[j];
              if (x.matches(sel)) found.push(x);
              if (x.shadowRoot) { walk(x.shadowRoot); texts.push(x.shadowRoot); }
            }
          })(document);
          var vw = innerWidth, vh = innerHeight, out = [];
          for (var i = 0; i < found.length && out.length < most; i++) {
            var e = found[i], r = e.getBoundingClientRect(), st = getComputedStyle(e);
            if (st.display === 'none' || st.visibility === 'hidden' || r.width === 0 || r.height === 0) continue;
            if (r.right <= 0 || r.bottom <= 0 || r.left >= vw || r.top >= vh) continue;
            var ref = S.of.get(e);
            if (!ref) { ref = prefix + 'e' + (S.next++); S.of.set(e, ref); S.refs[ref] = e; }
            var tag = e.tagName.toLowerCase(), type = (e.getAttribute('type') || 'text').toLowerCase();
            var label = (e.getAttribute('aria-label') || (tag === 'select' ? '' : e.innerText) || e.getAttribute('placeholder') || e.getAttribute('title') || (e.labels && e.labels.length ? e.labels[0].innerText : '') || e.getAttribute('name') || e.getAttribute('alt') || '').replace(/\\s+/g, ' ').trim().slice(0, 100);
            var kind = tag === 'a' ? 'link' : tag === 'input' ? ((type === 'submit' || type === 'button') ? 'button' : 'field:' + type) : tag === 'textarea' ? 'field:text' : tag === 'select' ? 'choice' : (e.getAttribute('role') || tag);
            if (!label && tag === 'input' && (type === 'submit' || type === 'button')) label = e.value || '';
            var item = { ref: ref, kind: kind, label: label };
            if (tag === 'a') item.href = e.href;
            if (type === 'checkbox' || type === 'radio') item.checked = e.checked;
            else if (tag === 'input' || tag === 'textarea') {
              var secret = type === 'password' || e.type === 'password' || /(^|\\s)(current-password|new-password|one-time-code|cc-number|cc-csc|cc-exp)(\\s|$)/i.test(e.getAttribute('autocomplete') || '');
              item.value = secret ? (e.value ? '(hidden)' : '') : String(e.value || '').slice(0, 100);
            }
            var states = [];
            [['pressed', 'pressed', 'not pressed'], ['checked', 'checked', 'not checked'], ['selected', 'selected', 'not selected'], ['expanded', 'expanded', 'collapsed']].forEach(function (a) {
              var v = e.getAttribute('aria-' + a[0]);
              if (a[0] === 'checked' && item.checked !== undefined) return;
              if (v === 'true' || v === 'mixed') states.push(a[1]); else if (v === 'false') states.push(a[2]);
            });
            // FR-486b: off by itself or with the group of fields it is in; a page may draw that like any other.
            if (e.matches(':disabled') || e.getAttribute('aria-disabled') === 'true') states.push('disabled');
            else if (e.readOnly) states.push('read-only');
            if (states.length) item.state = states.join(', ');
            out.push(item);
          }
          var text = (document.body && document.body.innerText) || '';
          texts.forEach(function (root) {
            // What shows of each root: not its style sheets or scripts, nothing undrawn.
            Array.prototype.forEach.call(root.children, function (c) {
              if (/^(STYLE|SCRIPT|LINK|TEMPLATE)$/.test(c.tagName) || !c.getClientRects().length) return;
              if (c.innerText) text += '\\n' + c.innerText;
            });
          });
          return JSON.stringify({ w: vw, h: vh, next: S.next, elements: out, text: text.replace(/\\n{3,}/g, '\\n\\n').trim().slice(0, 600) });
        })(\(PageScripts.literal(prefix)), \(start), \(most))
        """
    }

    struct Listing: Decodable {
        var w: Double
        var h: Double
        var next: Int
        var elements: [PageScripts.Element]
        var text: String
    }

    /// How an element of this world is found by its reference (for `RealInput.spot`): only in the
    /// world's own list, and only while it is still in the frame's page. Its point stays in the
    /// frame's own coordinates (`climb`): the frame's place in its parent is found there.
    static func lookup(_ ref: String) -> String {
        "climb = false; var S = Object.prototype.hasOwnProperty.call(window, '__lkFrame') ? window.__lkFrame : null; var e = (S && S.refs && S.refs[\(PageScripts.literal(ref))]) || null; if (e && !e.isConnected) e = null;"
    }

    /// In the parent of a frame, in this world: where the frame's point (`x`, `y`, in the frame's
    /// own coordinates) is in the parent's. The frame is the one frame element of the frame's
    /// size (`w` × `h`, its inside) whose address is of the frame's origin, or of that size alone
    /// when none says its origin (one made with no address, then sent there); it is scrolled
    /// into view, and what the parent shows at that point must be the frame itself.
    static func place(origin: String, w: Double, h: Double, x: Double, y: Double) -> String {
        // nosemgrep: latchkey-page-script-literal -- splices in literal(origin) and four Doubles only.
        """
        (function (origin, w, h, x, y) {
          var all = [], roots = 0;
          (function walk(root) {
            if (++roots > 200) return;
            var els = root.querySelectorAll('*');
            for (var j = 0; j < els.length; j++) {
              var f = els[j];
              if ((f.tagName === 'IFRAME' || f.tagName === 'FRAME') && Math.abs(f.clientWidth - w) < 1 && Math.abs(f.clientHeight - h) < 1) all.push(f);
              if (f.shadowRoot) walk(f.shadowRoot);
            }
          })(document);
          function originOf(f) { try { return new URL(f.src, location.href).origin; } catch (z) { return ''; } }
          var same = all.filter(function (f) { return originOf(f) === origin; });
          var c = same.length ? same : all;
          if (c.length === 0) return JSON.stringify({ missing: true });
          if (c.length > 1) return JSON.stringify({ several: c.length });
          var f = c[0];
          // A frame the page makes see-through or hidden isn't shown there, whatever is on top.
          for (var n = f; n && n.nodeType === 1; n = n.parentNode && n.parentNode.nodeType === 1 ? n.parentNode : (n.parentNode && n.parentNode.host) || null) {
            var cs = getComputedStyle(n);
            if (cs.visibility === 'hidden' || parseFloat(cs.opacity) < 0.1) return JSON.stringify({ hidden: true });
          }
          function at() {
            var b = f.getBoundingClientRect(), s = getComputedStyle(f);
            return { x: b.left + f.clientLeft + (parseFloat(s.paddingLeft) || 0) + x, y: b.top + f.clientTop + (parseFloat(s.paddingTop) || 0) + y };
          }
          var p = at();
          if (p.x < 0 || p.y < 0 || p.x >= innerWidth || p.y >= innerHeight) {
            f.scrollIntoView({ block: 'center', inline: 'center' });
            p = at();
            if (p.x < 0 || p.y < 0 || p.x >= innerWidth || p.y >= innerHeight) return JSON.stringify({ outside: true });
          }
          var hit = document.elementFromPoint(p.x, p.y);
          while (hit && hit.shadowRoot) { var inner = hit.shadowRoot.elementFromPoint(p.x, p.y); if (!inner || inner === hit) break; hit = inner; }
          if (hit !== f) {
            var words = hit ? (hit.innerText || hit.textContent || hit.getAttribute('aria-label') || '').replace(/\\s+/g, ' ').trim().slice(0, 60) : '';
            return JSON.stringify({ covered: hit ? hit.tagName.toLowerCase() + (words ? ' «' + words + '»' : '') : 'nothing' });
          }
          return JSON.stringify(p);
        })(\(PageScripts.literal(origin)), \(w), \(h), \(x), \(y))
        """
    }

    struct Place: Decodable {
        var x: Double?
        var y: Double?
        var missing: Bool?
        var several: Int?
        var outside: Bool?
        var covered: String?
        var hidden: Bool?
    }

    /// The note for Claude when a frame's place can't be found or isn't the frame's to click:
    /// nothing was clicked.
    static func refusal(_ ref: String, host: String, _ p: Place) -> String {
        if let c = p.covered {
            return
                "Nothing was clicked: where \(ref) is, the page draws something over \(host)'s frame (\(c)). Read the page with browser_look to see what is in front."
        }
        if p.hidden == true {
            return
                "Nothing was clicked: the page doesn't show \(host)'s frame with \(ref) (it is hidden or see-through)."
        }
        if p.outside == true {
            return "Nothing was clicked: \(host)'s frame with \(ref) can't be scrolled into view. Read the page again."
        }
        if let n = p.several {
            return
                "Nothing was clicked: the page has \(n) frames like \(host)'s with \(ref), so Latchkey can't tell which one it is."
        }
        return "Nothing was clicked: \(host)'s frame with \(ref) isn't on the page any more. Read the page again."
    }

    /// Where the focus is, as WebKit itself says which frame has it (`WKFrameInfo._isFocused`,
    /// WebKit's; no public name): in the page or a frame of its own, in one frame the page's
    /// reading can't reach (WebKit's lasting number for it and its site), or unknown: where WebKit
    /// doesn't say, the page is asked in this world (`focusInOtherFrame`), and a frame found that
    /// way can't be told from another.
    enum Focus: Equatable {
        case page
        case frame(id: UInt64, host: String)
        case unknown
    }

    static func focus(of view: WKWebView) async -> Focus {
        let focused = Selector(("_isFocused"))
        // 5 s: a busy Mac's frame tree took over 2 s, and no answer refuses.
        if let frames = await tree(of: view, within: .seconds(5)), let first = frames.first,
            first.info.responds(to: focused),
            let method = class_getInstanceMethod(Swift.type(of: first.info), focused)
        {
            typealias Get = @convention(c) (AnyObject, Selector) -> Bool
            let get = unsafeBitCast(method_getImplementation(method), to: Get.self)
            // Every such frame, however many: a cap here would let a page hide the focused one
            // behind enough others (security review 2026-11-30). Only WebKit's list is read.
            for i in unreached(frames, most: .max) where get(frames[i].info, focused) {
                return .frame(id: frames[i].id, host: frames[i].info.securityOrigin.host.lowercased())
            }
            return .page
        }
        let said = await RealInput.evaluate(view, focusInOtherFrame, in: world)
        return said == "" ? .page : .unknown
    }

    /// The site of the frame the page's own reading can't reach that has the focus; nil when the
    /// focus is in the page or a frame of its own. Keys then would go into another site's frame,
    /// which Claude didn't name (FR-498). An unknown answer counts as such a frame (fails closed).
    static func focusedFrame(of view: WKWebView) async -> String? {
        switch await focus(of: view) {
        case .page: return nil
        case .frame(_, let host): return host
        case .unknown: return "another site"
        }
    }

    /// Whether the focus is inside a frame the page's own scripts can't read (another site's,
    /// through closed shadow roots too): "frame", else "".
    static let focusInOtherFrame = """
        (function () {
          \(OtherFrames.activeElement)
          var a = active(document);
          for (var k = 0; k < 20 && a; k++) {
            if (rootOf(a) && active(rootOf(a))) { a = active(rootOf(a)); continue; }
            if (a.tagName === 'IFRAME' || a.tagName === 'FRAME') {
              var d = null;
              try { d = a.contentDocument; } catch (z) { d = null; }
              if (!d) return 'frame';
              if (active(d)) { a = active(d); continue; }
            }
            break;
          }
          return '';
        })()
        """

    /// The element `ref` names in this world of its frame, as `e`: nil when it is gone.
    private static func element(_ ref: String) -> String {
        "var S = Object.prototype.hasOwnProperty.call(window, '__lkFrame') ? window.__lkFrame : null; var e = (S && S.refs && S.refs[\(PageScripts.literal(ref))]) || null; if (e && !e.isConnected) e = null;"
    }

    /// Moves the frame's focus to the element as Tab would (a button, a link, a checkbox Claude
    /// presses keys on): "ok", or "missing".
    static func focusScript(_ ref: String) -> String {
        "(function () { \(element(ref)) if (!e) return 'missing'; if (e.focus) e.focus(); return 'ok'; })()"
    }

    /// "yes" while this frame has the page's focus, as WebKit says (`Document.prototype.hasFocus`,
    /// by the prototype so the frame's page can't stand in for it), else "no".
    static let hasPageFocus =
        "(function () { try { return Document.prototype.hasFocus.call(document) ? 'yes' : 'no'; } catch (x) { return 'no'; } })()"

    /// "yes" while the frame's page has the control turned off.
    static func turnedOff(_ ref: String) -> String {
        // nosemgrep: latchkey-page-script-literal -- element() quotes the reference itself.
        "(function () { \(element(ref)) return e && (e.matches(':disabled') || e.getAttribute('aria-disabled') === 'true') ? 'yes' : 'no'; })()"
    }

    /// "ok" while the element is in the frame's page, else "missing".
    static func exists(_ ref: String) -> String {
        "(function () { \(element(ref)) return e ? 'ok' : 'missing'; })()"
    }

    /// Spec 013 FR-1379: names the element for the sign-in scripts in a frame of the
    /// saved site, as they name fields on the page (`data-latchkey`); only in such a frame (the
    /// caller checked the frame's site), never another site's. "ok"; "missing"; "several" when
    /// another element of the frame already carries that name (security review 2026-11-29: the
    /// scripts would take the first, a decoy).
    static func nameField(_ ref: String) -> String {
        // nosemgrep: latchkey-page-script-literal -- splices in literal(ref) only.
        """
        (function (ref) {
          \(element(ref))
          if (!e) return 'missing';
          var n = 0, roots = 0;
          (function walk(root) {
            if (++roots > 200) return;
            var all = root.querySelectorAll('*');
            for (var j = 0; j < all.length; j++) {
              if (all[j] !== e && all[j].getAttribute('data-latchkey') === ref) n++;
              if (all[j].shadowRoot) walk(all[j].shadowRoot);
            }
          })(document);
          if (n) return 'several';
          e.setAttribute('data-latchkey', ref);
          return 'ok';
        })(\(PageScripts.literal(ref)))
        """
    }

    /// Takes the one element of the frame's page a sign-in script named `ref` (its
    /// `data-latchkey`, also inside shadow roots) into this world's list, so the verified click
    /// (FR-497) can reach it: "ok", or "missing" / "several" when not exactly one carries it.
    /// `token`: this fill's own mark (`data-latchkey-fill`, stamped by `fillPlan`), which the
    /// element must carry too.
    static func adopt(_ ref: String, token: String) -> String {
        // nosemgrep: latchkey-page-script-literal -- splices in literal(ref) only.
        """
        (function (ref, token) {
          var S = Object.prototype.hasOwnProperty.call(window, '__lkFrame') ? window.__lkFrame : null;
          if (!S || !S.refs) return 'missing';
          var found = [], roots = 0;
          (function walk(root) {
            if (++roots > 200) return;
            var all = root.querySelectorAll('*');
            for (var j = 0; j < all.length; j++) {
              if (all[j].getAttribute('data-latchkey') === ref && all[j].getAttribute('data-latchkey-fill') === token) found.push(all[j]);
              if (all[j].shadowRoot) walk(all[j].shadowRoot);
            }
          })(document);
          if (found.length !== 1) return found.length ? 'several' : 'missing';
          S.refs[ref] = found[0];
          return 'ok';
        })(\(PageScripts.literal(ref)), \(PageScripts.literal(token)))
        """
    }

    /// Whether the frame's focus is on the element (through shadow roots, closed ones too):
    /// "yes", "no", or "missing".
    /// "yes" only while this frame is the one with the page's focus (WebKit's own
    /// `Document.prototype.hasFocus`, by the prototype so the frame's page can't stand in for
    /// it) and its focused element is that element; "blur" when the focus is elsewhere in the
    /// page (another frame, the page itself); "no" for another element of the frame; "missing".
    /// The frame answers this itself, at once: WebKit's frame tree, asked per key before, didn't
    /// answer within 5 s on a busy Mac.
    static func holdsFocus(_ ref: String) -> String {
        "(function () { \(element(ref)) if (!e) return 'missing'; var has = false; try { has = Document.prototype.hasFocus.call(document); } catch (x) { has = false; } if (!has) return 'blur'; \(activeElement) var a = active(document); for (var k = 0; k < 20 && a && a.shadowRoot && active(a.shadowRoot); k++) a = active(a.shadowRoot); return a === e ? 'yes' : 'no'; })()"
    }

    /// `active(root)`: the focused element of a document or shadow root by the prototypes' own
    /// getters: an element the page names `activeElement` (`<img name=activeElement>`, which a
    /// document's named properties put over the getter) reads as nothing of the page's choosing
    /// (security review 2026-11-29).
    static let activeElement =
        "function active(r) { var D = Object.getOwnPropertyDescriptor(Document.prototype, 'activeElement'), R = Object.getOwnPropertyDescriptor(ShadowRoot.prototype, 'activeElement'); try { return D.get.call(r); } catch (x) { try { return R.get.call(r); } catch (y) { return null; } } }"
        // An element's shadow root, never the browser's own (a date field keeps the focus in it).
        + " function rootOf(e) { var s = e.shadowRoot; return s && (s.mode === 'open' || s.mode === 'closed') ? s : null; }"

    /// The answer for an action on a reference in another site's frame that Latchkey doesn't do
    /// there (FR-498).
    static func onlyPointer(_ ref: String) -> String {
        "\(ref) is in another site's frame: there Latchkey clicks, hovers, types, presses keys, chooses in lists, scrolls and attaches files (browser_act with \(ref)); it doesn't save or run scripts there, and types a saved sign-in only into a frame of that sign-in's site. Nothing was done."
    }
}
