import AppKit
import WebKit

/// A real mouse and keyboard for a page of Latchkey's own browser (spec 005 FR-478 to FR-485,
/// spec 013 FR-1377; decided 2026-11-25: "an approach that looks as much as humans look
/// on browsers ... no complex tricks with JavaScript"). AppKit's own mouse and key events, made
/// here for the view's never-shown window and handed straight to the view, as WebKit's own tests
/// do: WebKit turns them into the page's trusted events and does what the browser does for them.
/// They never go through the window server or a posted `CGEvent`, so no other app sees them, and
/// the Owner's pointer and keyboard are never touched (Constitution IV). A key the page doesn't
/// take WebKit hands back to the app, as Safari's does, where a Command shortcut could reach
/// Latchkey's own menu: so only harmless shortcuts are pressed (`allowedCommand`, security
/// review 2026-11-25). Key characters are never logged (spec 013 FR-1377: a password goes this
/// way).
@MainActor
enum RealInput {
    /// Latchkey's own script world for finding where to click and for counting the events the
    /// page took: the page's scripts can't change what it uses (rule 1 of
    /// `.claude/rules/secrets-and-pages.md`). It sees inside closed shadow roots (FR-466a).
    static let world = OtherFrames.seeing("latchkey-ui")
    /// FR-485: the longest one step (a click, a key) waits for the page to take its events.
    static let stepLimit: Duration = .seconds(10)

    /// Tells Latchkey, as each one comes, of the trusted pointer-up, mouse-up, key-up and input
    /// events, in every frame, through a message handler only this world has (`InputSignal`):
    /// nothing asks the page (asking it after every key kept a busy Mac busier). Added
    /// before the page's own scripts, on the window, while capturing, so the
    /// page can't stop it seeing them. With each key-up, whether the page took the key down
    /// (`defaultPrevented`); with each keypress and beforeinput, the reference of the element the
    /// character went into, inside shadow roots too (spec 013 FR-1377).
    static let counter = """
        (function () {
          if (window.__lkInput) return;
          try { Object.defineProperty(window, '__lkInput', { value: true }); } catch (x) { return; }
          var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.latchkeyInput;
          if (!h) return;
          var last = null;
          function send(m) { try { h.postMessage(m); } catch (x) {} }
          function up(ev) { if (ev.isTrusted) send({ k: 'up' }); }
          window.addEventListener('pointerup', up, true);
          window.addEventListener('mouseup', up, true);
          window.addEventListener('keydown', function (ev) { if (ev.isTrusted) { last = ev; if (meant()) send({ k: 'down' }); } }, true);
          window.addEventListener('keyup', function (ev) { if (ev.isTrusted) send({ k: 'key', p: !!(last && last.defaultPrevented) }); }, true);
          window.addEventListener('input', function (ev) { if (ev.isTrusted && meant()) send({ k: 'input' }); }, true);
          // In a frame the page can't read (another site's, or inside one) no key does anything, unless
          // Latchkey typed for that very frame a moment ago (`allowKeys`): asked here, as the key
          // comes, because such a frame can take the focus at any moment (FR-498). Only the window's own
          // property counts: an element named like it is no permission. A frame can still get rid of
          // these listeners (`document.open()`); then its keys aren't told to Latchkey either, and
          // typing ends at the first one (`RealInput.type`). A key's release alone isn't told as
          // stray: a Tab the page took moves the focus before it. `beforeinput` isn't among them: a
          // frame's own `execCommand` gives a trusted one too, and is the frame's business; a person's
          // text gives `textInput` first.
          function others() {
            try { for (var w = window; w !== w.parent; w = w.parent) if (!w.parent.document) return true; } catch (x) { return true; }
            return false;
          }
          function meant() {
            return !others() || (Object.prototype.hasOwnProperty.call(window, '__lkKeys') && Date.now() < window.__lkKeys);
          }
          function stray(ev) {
            if (!ev.isTrusted || meant()) return;
            ev.preventDefault();
            ev.stopImmediatePropagation();
            if (ev.type !== 'keyup') send({ k: 'stray' });
          }
          ['keydown', 'keypress', 'keyup', 'textInput', 'compositionstart', 'compositionupdate',
            'compositionend'].forEach(function (k) { window.addEventListener(k, stray, true); });
          function went(ev) {
            if (!ev.isTrusted) return;
            var t = ev.composedPath ? ev.composedPath()[0] : ev.target;
            // The node itself, marked by Latchkey in this world (`markField`), and this world's own
            // getters: the page can copy a reference or a type attribute, not the node (security
            // review 2026-11-25).
            var mine = !!(window.__lkField && t === window.__lkField);
            send({ k: 'target', t: mine ? 'field' : 'other', y: String((t && t.tagName === 'INPUT' && t.type) || '') });
          }
          window.addEventListener('keypress', went, true);
          window.addEventListener('beforeinput', went, true);
        })();
        """

    static let handlerName = "latchkeyInput"

    /// Run in a frame of another site right before Latchkey types or presses keys for it: its page takes
    /// them until then, or until `refuseKeys`. A time of day, not a span: a busy frame that runs this
    /// late gets no more for it.
    static func allowKeys(until time: Date) -> String {
        "window.__lkKeys = \(Int(time.timeIntervalSince1970 * 1000)); 'ok'"
    }
    static let refuseKeys = "window.__lkKeys = 0; 'ok'"

    /// Marks the element `ref` names as the field the next characters must go into, in this
    /// world of the frame it is in (spec 013 FR-1377), only when it is the one element with that
    /// reference and has the focus; "ok", else "missing", "several" or "notfocused".
    static func markField(_ ref: String, token: String) -> String {
        // nosemgrep: latchkey-page-script-literal -- besides literal() and the fixed `deep`, nothing.
        """
        (function (ref, token) {
          \(PageScripts.deep)
          // An earlier mark goes, in every frame this world reaches (third review 2026-11-25).
          (function clear(w) {
            try { w.__lkField = null; for (var i = 0; i < w.frames.length; i++) clear(w.frames[i]); } catch (x) {}
          })(window);
          // The element with this fill's token and reference: a decoy the page gave another
          // reference (or a token, which a private world cannot read) is never marked.
          var e = __lkByRef(ref);
          if (!e || __lkTokenOf(e) !== token) return e ? 'notfocused' : 'missing';
          // And it is what the click put the focus on, as this world sees it.
          var a = document.activeElement;
          for (var k = 0; k < 20 && a; k++) {
            var s = __lkRoot(a);
            if (s && s.activeElement) { a = s.activeElement; continue; }
            if (a.tagName === 'IFRAME' || a.tagName === 'FRAME') {
              var d = null;
              try { d = a.contentDocument; } catch (z) { d = null; }
              if (d && d.activeElement) { a = d.activeElement; continue; }
            }
            break;
          }
          if (a !== e) return 'notfocused';
          var w = e.ownerDocument && e.ownerDocument.defaultView;
          if (!w) return 'missing';
          w.__lkField = e;
          return 'ok';
        })(\(PageScripts.literal(ref)), \(PageScripts.literal(token)))
        """
    }

    static var userScript: WKUserScript {
        WKUserScript(source: counter, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)
    }

    /// The Owner's clipboard stays out of reach (Constitution IV; security review 2026-11-25): a
    /// real click or key lets a page copy, cut, or read the clipboard, and a read shows WebKit's
    /// own Paste menu. In the page's world, before its scripts, in every frame: the clipboard API
    /// refuses, and copy, cut, and paste commands do nothing. Not to make a page work (FR-488).
    static let noClipboard = """
        (function () {
          try {
            var refuse = function () { return Promise.reject(new DOMException('The clipboard is not available.', 'NotAllowedError')); };
            var places = [window.Clipboard && Clipboard.prototype, navigator.clipboard].filter(Boolean);
            places.forEach(function (c) {
              ['read', 'readText', 'write', 'writeText'].forEach(function (k) {
                try { Object.defineProperty(c, k, { value: refuse, writable: false, configurable: false }); } catch (x) {}
              });
            });
            var ex = Document.prototype.execCommand;
            Object.defineProperty(Document.prototype, 'execCommand', { value: function (cmd) {
              if (/^(copy|cut|paste)$/i.test(String(cmd))) return false;
              return ex.apply(this, arguments);
            }, writable: false, configurable: false });
          } catch (x) {}
        })();
        """

    static var clipboardScript: WKUserScript {
        WKUserScript(source: noClipboard, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    /// Command shortcuts pressed in a page (FR-481): select all, undo and redo, and Command with
    /// an arrow or Backspace (moving and deleting in a field). Any other could reach Latchkey's
    /// own menu when the page doesn't take it (Cmd+Q quits, Cmd+, opens Settings on the screen).
    static func allowedCommand(_ k: PageScripts.Key) -> Bool {
        guard k.meta else { return true }
        let key = k.key.lowercased()
        if key == "a" { return !k.shift && !k.alt && !k.ctrl }
        if key == "z" { return !k.alt && !k.ctrl }
        return ["arrowup", "arrowdown", "arrowleft", "arrowright", "backspace"].contains(key) && !k.ctrl
    }

    // MARK: where

    /// Where a person would click the element `ref` names: scrolled into view first, the middle of
    /// its first box that shows, in the top page's coordinates; and what is drawn there.
    struct Spot: Decodable, Sendable {
        var missing: Bool?
        /// FR-484: a list, colour, or date field: not clicked ("list", "colour", "date").
        var refuse: String?
        /// Nothing of it shows (no box on the page).
        var hidden: Bool?
        var x: Double?
        var y: Double?
        /// What is on top at that point when it isn't the element (FR-479).
        var covered: String?
        /// The element's tag and type, lower case: "input:text", "select", "button".
        var kind: String?
        /// A field that takes typing (input of a text kind, textarea, contenteditable).
        var field: Bool?
        /// It holds something (a field's value, an editor's text).
        var filled: Bool?
        /// The page has it switched off ("disabled", which never gets the focus) or takes no changes
        /// of it ("read-only").
        var off: String?
        /// A date or time field: typed into after `focus()`, not clicked (FR-484).
        var dateField: Bool?
        /// The inside of the window the element is in (its frame's, for one in a frame): how
        /// another site's frame is told apart in its parent (`OtherFrames.place`).
        var vw: Double?
        var vh: Double?
    }

    /// The script that answers a `Spot` (JSON) for `ref`. `scroll`: scroll it into view first.
    /// `lookup`: how the element is found, when not by the page's reference attribute (in
    /// another site's frame, `OtherFrames.lookup`); it sets `e`, and may set `climb` false.
    static func spot(_ ref: String, scroll: Bool = true, lookup: String? = nil) -> String {
        // nosemgrep: latchkey-page-script-literal -- besides literal(), the fixed `deep` and `over`, and Latchkey's own lookup, only a Bool.
        """
        (function (ref, scroll) {
          \(PageScripts.deep)
          \(PageScripts.over)
          var climb = true;
          \(lookup ?? "var e = __lkByRef(ref);")
          if (!e) return JSON.stringify({ missing: true });
          var tag = e.tagName.toLowerCase(), type = (e.getAttribute('type') || (tag === 'input' ? 'text' : '')).toLowerCase();
          var kind = tag + (tag === 'input' ? ':' + type : '');
          var out = { kind: kind };
          if (e.matches(':disabled')) out.off = 'disabled'; else if (e.readOnly) out.off = 'read-only';
          if (tag === 'label' && e.control) { var ct = e.control; var ctt = (ct.getAttribute('type') || '').toLowerCase(); if ((ct.tagName === 'SELECT' && !ct.multiple && !(ct.size > 1)) || ctt === 'color' || ['date', 'datetime-local', 'month', 'week', 'time'].indexOf(ctt) >= 0) { out.refuse = 'picker'; return JSON.stringify(out); } }
          if (tag === 'select' && !e.multiple && !(e.size > 1)) { out.refuse = 'list'; return JSON.stringify(out); }
          if (tag === 'input' && type === 'color') { out.refuse = 'colour'; return JSON.stringify(out); }
          if (tag === 'input' && ['date', 'datetime-local', 'month', 'week', 'time'].indexOf(type) >= 0) { out.dateField = true; out.refuse = 'date'; }
          var texty = ['text', 'search', 'email', 'url', 'tel', 'password', 'number', ''].indexOf(type) >= 0;
          out.field = !!((tag === 'input' && texty) || tag === 'textarea' || e.isContentEditable);
          out.filled = out.field ? !!(e.isContentEditable ? (e.textContent || '').length : String(e.value || '').length) : false;
          var win = e.ownerDocument.defaultView;
          out.vw = win.innerWidth; out.vh = win.innerHeight;
          function box() {
            var rs = e.getClientRects();
            for (var i = 0; i < rs.length; i++) if (rs[i].width > 0 && rs[i].height > 0) return rs[i];
            return null;
          }
          var r = box();
          if (!r) { out.hidden = true; return JSON.stringify(out); }
          if (scroll && (r.top < 0 || r.left < 0 || r.bottom > win.innerHeight || r.right > win.innerWidth)) {
            e.scrollIntoView({ block: 'center', inline: 'center' });
            r = box();
            if (!r) { out.hidden = true; return JSON.stringify(out); }
          }
          var left = Math.max(r.left, 0), right = Math.min(r.right, win.innerWidth);
          var top = Math.max(r.top, 0), bottom = Math.min(r.bottom, win.innerHeight);
          if (right <= left || bottom <= top) { out.hidden = true; return JSON.stringify(out); }
          var x = (left + right) / 2, y = (top + bottom) / 2;
          // Into the top page's coordinates through frames of the same site.
          var w = win;
          while (climb && w !== w.parent) {
            var fe = null;
            try { fe = w.frameElement; } catch (z) { fe = null; }
            if (!fe) break;
            var fr = fe.getBoundingClientRect(), fs = getComputedStyle(fe);
            x += fr.left + fe.clientLeft + (parseFloat(fs.paddingLeft) || 0);
            y += fr.top + fe.clientTop + (parseFloat(fs.paddingTop) || 0);
            w = w.parent;
          }
          out.x = x; out.y = y;
          function hitAt(doc, px, py) {
            var h = doc.elementFromPoint(px, py);
            while (h && __lkRoot(h)) { var inner = __lkRoot(h).elementFromPoint(px, py); if (!inner || inner === h) break; h = inner; }
            if (h && (h.tagName === 'IFRAME' || h.tagName === 'FRAME')) {
              var d = null;
              try { d = h.contentDocument; } catch (z) { d = null; }
              if (d) {
                var hr = h.getBoundingClientRect(), hs = getComputedStyle(h);
                var inside = hitAt(d, px - hr.left - h.clientLeft - (parseFloat(hs.paddingLeft) || 0), py - hr.top - h.clientTop - (parseFloat(hs.paddingTop) || 0));
                if (inside) return inside;
              }
            }
            return h;
          }
          function within(n) { for (; n; n = n.parentNode || n.host) if (n === e) return true; return false; }
          var hit = hitAt(document, x, y);
          var label = e.labels && Array.prototype.some.call(e.labels, function (l) { return hit && l.contains(hit); });
          function picker(n) {
            for (; n && n.tagName; n = n.parentNode || n.host) {
              var nt = (n.getAttribute('type') || '').toLowerCase();
              if (n.tagName === 'SELECT' && !n.multiple && !(n.size > 1)) return true;
              if (n.tagName === 'INPUT' && (nt === 'color' || ['date', 'datetime-local', 'month', 'week', 'time'].indexOf(nt) >= 0)) return true;
              if (n.tagName === 'LABEL' && n.control && n.control !== e && picker(n.control)) return true;
            }
            return false;
          }
          if (hit && !within(hit) && !label) {
            if (picker(hit)) out.refuse = 'picker';
            var named = hit;
            while (named && !(named.getAttribute && __lkRefOf(named))) named = named.parentNode || named.host;
            out.covered = __lkOver(hit, named ? __lkRefOf(named) : '');
          }
          return JSON.stringify(out);
        })(\(PageScripts.literal(ref)), \(scroll ? "true" : "false"))
        """
    }

    /// What has the focus, as the input world sees it (through frames and shadow roots):
    /// "select" for a one-line list (FR-484), else its tag and reference, like "input e5", neither in the page's own
    /// words ("element" for a tag that isn't a standard one).
    static let focused = """
        (function () {
          \(PageScripts.deep)
          \(PageScripts.said)
          \(OtherFrames.activeElement)
          var a = active(document);
          for (var k = 0; k < 20 && a; k++) {
            if (rootOf(a) && active(rootOf(a))) { a = active(rootOf(a)); continue; }
            if (a.tagName === 'IFRAME' || a.tagName === 'FRAME') {
              var d = null;
              try { d = a.contentDocument; } catch (z) { d = null; }
              if (d && active(d)) { a = active(d); continue; }
            }
            break;
          }
          // A frame's own body is nothing too, but an editor's body is typed in.
          if (!a || ((a === a.ownerDocument.body || a === a.ownerDocument.documentElement) && !a.isContentEditable)) return '';
          if (a.tagName === 'SELECT' && !a.multiple && !(a.size > 1)) return 'select';
          var at = (a.getAttribute('type') || '').toLowerCase();
          if (a.tagName === 'INPUT' && (at === 'color' || ['date', 'datetime-local', 'month', 'week', 'time'].indexOf(at) >= 0)) return 'select';
          return __lkTag(a) + (__lkSafeRef(__lkRefOf(a)) ? ' ' + __lkRefOf(a) : '');
        })()
        """

    /// Moves the focus to the element, as Tab would (a button or link Claude presses keys in,
    /// a date field): `focus()` in Latchkey's world; the keys after it are real.
    static func focus(_ ref: String) -> String {
        // nosemgrep: latchkey-page-script-literal -- besides literal() and the fixed `deep`, nothing.
        """
        (function (ref) {
          \(PageScripts.deep)
          var e = __lkByRef(ref);
          if (!e) return 'missing';
          if (e.focus) e.focus();
          return 'ok';
        })(\(PageScripts.literal(ref)))
        """
    }

    // MARK: the mouse

    /// The window's point for a point of the page (CSS pixels from its top left): the view fills
    /// the window, whose own coordinates start at the bottom left.
    static func windowPoint(_ x: Double, _ y: Double, in view: WKWebView) -> NSPoint {
        let inView = NSPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y)
        return view.convert(inView, to: nil)
    }

    private static var eventNumber = 0

    private static func mouse(_ type: NSEvent.EventType, _ p: NSPoint, _ window: NSWindow, clicks: Int) -> NSEvent? {
        eventNumber += 1
        return NSEvent.mouseEvent(
            with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: clicks,
            pressure: type == .leftMouseDown ? 1 : 0)
    }

    /// The pointer moves onto the point (from a little to its left and above, as a hand brings
    /// it), as a mouse's moves do.
    static func move(to p: NSPoint, in view: WKWebView) async {
        guard let window = view.window else { return }
        for q in [NSPoint(x: p.x - 12, y: p.y + 8), p] {
            if let e = mouse(.mouseMoved, q, window, clicks: 0) { deliverMove(e, to: view) }
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    /// A pointer move goes where macOS sends one: to the owner of the view's tracking area for
    /// pointer moves. A WKWebView takes moves only from there (a move handed to the view itself
    /// is dropped, so as not to count it twice), which is why hover reached no page (WebKit's
    /// WKMouseTrackingObserver; seen on macOS 26; spec 005 FR-482).
    static func deliverMove(_ e: NSEvent, to view: WKWebView) {
        let owners = view.trackingAreas.filter { $0.options.contains(.mouseMoved) }.compactMap { $0.owner as? NSObject }
        let selector = #selector(NSResponder.mouseMoved(with:))
        guard let owner = owners.first(where: { $0 !== view && $0.responds(to: selector) }) else {
            view.mouseMoved(with: e)
            return
        }
        _ = owner.perform(selector, with: e)
    }

    /// A press that lasts (FR-478a): how long, and `goesOn`, asked soon after the press and then
    /// twice a second; on false the button is let go at once.
    struct Hold {
        var time: Duration
        var goesOn: @MainActor () async -> Bool
    }

    /// A click as a mouse makes it: the pointer moves there, presses, and lets go; then waits for
    /// the page to take the release (FR-485).
    static func click(at p: NSPoint, in view: WKWebView, hold: Hold? = nil) async {
        await move(to: p, in: view)
        await press(at: p, in: view, hold: hold)
    }

    /// The button pressed and let go where the pointer is (`move` brought it there); then waits
    /// for the page to take the release (FR-485). A hold cut short (its `goesOn`, or the call was
    /// given up) lets go outside the page, so that it is no click on what is there by then. The
    /// wait after a hold is short: a button that is done when held long enough is often switched
    /// off by then, and takes no release.
    static func press(at p: NSPoint, in view: WKWebView, hold: Hold? = nil) async {
        guard let window = view.window else { return }
        let before = await count(view, "up")
        if let e = mouse(.leftMouseDown, p, window, clicks: 1) { view.mouseDown(with: e) }
        var up = p
        if let hold {
            if !(await held(hold)) { up = NSPoint(x: -10, y: -10) }
        } else {
            try? await Task.sleep(for: .milliseconds(60))
        }
        if let e = mouse(.leftMouseUp, up, window, clicks: 1) { view.mouseUp(with: e) }
        // FR-478b: a page that asks something takes the release only once it is answered.
        guard let signal = signals[ObjectIdentifier(view)] else { return }
        _ = await signal.until(within: hold == nil ? stepLimit : .seconds(2)) {
            signal.count("up") > before || signal.asking
        }
    }

    /// Waits out the hold; false when it was cut short.
    private static func held(_ hold: Hold) async -> Bool {
        let end = ContinuousClock.now + hold.time
        var pause: Duration = .milliseconds(100)
        while ContinuousClock.now < end {
            try? await Task.sleep(for: min(pause, end - ContinuousClock.now))
            guard !Task.isCancelled, await hold.goesOn() else { return false }
            pause = .milliseconds(500)
        }
        return true
    }

    // MARK: the keyboard

    /// One key of a US keyboard: what it types, its key code (`kVK_*`), and its modifiers.
    struct Stroke: Equatable, Sendable {
        var characters: String
        var ignoringModifiers: String
        var keyCode: UInt16
        var flags: NSEvent.ModifierFlags
    }

    /// A US keyboard's keys for the characters it types without Shift, and with it.
    static let plain: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
        "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, " ": 49, "`": 50,
    ]
    static let shifted: [Character: UInt16] = [
        "!": 18, "@": 19, "#": 20, "$": 21, "^": 22, "%": 23, "+": 24, "(": 25, "&": 26, "_": 27, "*": 28, ")": 29,
        "}": 30, "{": 33, "\"": 39, ":": 41, "|": 42, "<": 43, "?": 44, ">": 47, "~": 50,
    ]

    /// The key that types `ch` on a US keyboard; nil for a character no key types (FR-480:
    /// those arrive as text, `insertText`).
    static func stroke(for ch: Character) -> Stroke? {
        let s = String(ch)
        if ch == "\n" || ch == "\r" { return Stroke(characters: "\r", ignoringModifiers: "\r", keyCode: 36, flags: []) }
        if ch == "\t" { return Stroke(characters: "\t", ignoringModifiers: "\t", keyCode: 48, flags: []) }
        if let code = plain[ch] { return Stroke(characters: s, ignoringModifiers: s, keyCode: code, flags: []) }
        if ch.isASCII, ch.isUppercase, let lower = ch.lowercased().first, let code = plain[lower] {
            return Stroke(characters: s, ignoringModifiers: s, keyCode: code, flags: .shift)
        }
        if let code = shifted[ch] { return Stroke(characters: s, ignoringModifiers: s, keyCode: code, flags: .shift) }
        return nil
    }

    /// Keys by the name the page's `KeyboardEvent.key` gives them (`PageScripts.Key`): what the
    /// keyboard sends for each.
    static let named: [String: (String, UInt16, NSEvent.ModifierFlags)] = [
        "Enter": ("\r", 36, []), "Tab": ("\t", 48, []), "Escape": ("\u{1B}", 53, []),
        "Backspace": ("\u{7F}", 51, []), "Delete": ("\u{F728}", 117, .function), " ": (" ", 49, []),
        "ArrowUp": ("\u{F700}", 126, [.numericPad, .function]),
        "ArrowDown": ("\u{F701}", 125, [.numericPad, .function]),
        "ArrowLeft": ("\u{F702}", 123, [.numericPad, .function]),
        "ArrowRight": ("\u{F703}", 124, [.numericPad, .function]), "Home": ("\u{F729}", 115, .function),
        "End": ("\u{F72B}", 119, .function), "PageUp": ("\u{F72C}", 116, .function),
        "PageDown": ("\u{F72D}", 121, .function),
    ]

    /// The stroke for a key Claude names (`PageScripts.Key`), modifiers included; nil when no key
    /// of a US keyboard gives it.
    static func stroke(for key: PageScripts.Key) -> Stroke? {
        var s: Stroke
        if let n = named[key.key] {
            s = Stroke(characters: n.0, ignoringModifiers: n.0, keyCode: n.1, flags: n.2)
        } else if key.key.count == 1, let ch = key.key.first, let k = stroke(for: ch) {
            s = k
        } else {
            return nil
        }
        if key.shift { s.flags.insert(.shift) }
        if key.ctrl { s.flags.insert(.control) }
        if key.alt { s.flags.insert(.option) }
        if key.meta {
            s.flags.insert(.command)
            // With Command, a letter comes as itself (Cmd+A is "a").
            s.characters = s.ignoringModifiers.lowercased()
        }
        return s
    }

    private static func key(_ type: NSEvent.EventType, _ s: Stroke, _ window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: s.flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: s.characters,
            charactersIgnoringModifiers: s.ignoringModifiers, isARepeat: false, keyCode: s.keyCode)
    }

    /// Presses and releases one key, then waits until the page has taken every key sent so far
    /// (FR-485). With Command it goes as a key equivalent, as AppKit sends shortcuts. Answers
    /// whether it was pressed where it was meant to be: the release alone doesn't say so, as the
    /// focus can move in between.
    @discardableResult
    static func press(_ s: Stroke, in view: WKWebView) async -> Bool {
        guard let window = view.window else { return false }
        let signal = signals[ObjectIdentifier(view)]
        signal?.sentKeys += 1
        signal?.pressing()
        // Where this key's character goes is told afresh: an older word never counts for it.
        signal?.clearTarget()
        if let down = key(.keyDown, s, window) {
            if s.flags.contains(.command) {
                _ = view.performKeyEquivalent(with: down)
            } else {
                view.keyDown(with: down)
            }
        }
        try? await Task.sleep(for: .milliseconds(15))
        if let up = key(.keyUp, s, window) { view.keyUp(with: up) }
        return await settle(view) && (signal?.arrived ?? false)
    }

    /// Whether the last key's press reached the page, or the frame it was for. Unlike `press`, it doesn't ask for
    /// the release too, which a page that the key sent elsewhere, or that asks something, may never tell.
    static func arrived(_ view: WKWebView) -> Bool { signals[ObjectIdentifier(view)]?.arrived ?? false }

    /// Waits until the page has taken every key sent to it in this action, at most `within`;
    /// answers whether it did. Woken by the page's own word (`InputSignal.until`), never by
    /// looking again every few milliseconds: with dozens of pages in one program those
    /// looks took the main thread, so a key's release came 0.75 s late.
    @discardableResult
    static func settle(_ view: WKWebView, within: Duration = stepLimit) async -> Bool {
        guard let signal = signals[ObjectIdentifier(view)] else { return false }
        return await signal.until(within: within) { signal.count("key") >= signal.sentKeys }
    }

    /// A new action starts counting keys from what the page took so far: a key-up that never
    /// came (a page that went away mid-key) doesn't hold later actions up (security review
    /// 2026-11-25).
    static func begin(_ view: WKWebView) { signals[ObjectIdentifier(view)]?.restart() }

    /// Text no key of a US keyboard types (é, an emoji), as the Character Viewer gives it: input
    /// without a key (FR-480). It doesn't wait in line with the keys, so the keys before it are
    /// taken first ("Café" came out "Caéf" on a busy Mac, 2026-11-25); when they aren't taken in
    /// time, it isn't typed at all (it would land before them: "Céaf" on a busy Mac).
    /// Answers whether it was typed and the page took it.
    @discardableResult
    static func insert(_ text: String, in view: WKWebView, within: Duration = stepLimit) async -> Bool {
        guard await settle(view, within: within) else { return false }
        signals[ObjectIdentifier(view)]?.clearTarget()
        let before = await count(view, "input")
        // The responder's insertText, which the view takes as an input method's text.
        view.insertText(text)
        return await wait(view, "input", after: before)
    }

    /// Types `text` into what has the focus, a key per character (FR-480), each only once the page
    /// has taken the one before: a frame of another site that took the focus and tells Latchkey
    /// nothing gets one character at most (FR-498). Answers how many characters were typed and
    /// whether the page took them all; typing stops at a character that can't follow in order.
    /// `going`: asked before each character; typing stops once it says no, or once a character came to
    /// another site's frame (`InputSignal.strayed`).
    static func type(
        _ text: String, in view: WKWebView, while going: () -> Bool = { true }
    ) async -> (count: Int, taken: Bool) {
        var n = 0
        for ch in text {
            if Task.isCancelled || !going() || strayed(view) { return (n, false) }
            if let s = stroke(for: ch) {
                guard await press(s, in: view) else { return (n + 1, false) }
            } else if !(await insert(String(ch), in: view)) {
                return (n, false)
            }
            n += 1
        }
        return (n, !strayed(view))
    }

    /// Which frame's word on keys and text counts from here (`InputSignal.only`): the one keys go to on
    /// purpose, or any that the page can read (nil).
    static func only(_ frame: WKFrameInfo?, in view: WKWebView) {
        signals[ObjectIdentifier(view)]?.only = frame.map(OtherFrames.id)
    }

    /// Whether a key meant for one frame went elsewhere in the page (`InputSignal.elsewhere`).
    static func wentElsewhere(_ view: WKWebView) -> Bool { signals[ObjectIdentifier(view)]?.elsewhere ?? false }

    /// Call it before asking the page anything, and what it gives once the page answered: a key pressed before the
    /// question has then been told, or never will be (`InputSignal.late`).
    static func asked(_ view: WKWebView) -> @MainActor () -> Void {
        guard let signal = signals[ObjectIdentifier(view)] else { return {} }
        let pressed = signal.pressed
        return { signal.answered(pressed) }
    }

    // MARK: waiting

    /// Each page's `InputSignal`, by its view (registered by `LockedBrowser`).
    private static var signals: [ObjectIdentifier: InputSignal] = [:]
    static func register(_ signal: InputSignal, for view: WKWebView) { signals[ObjectIdentifier(view)] = signal }
    static func unregister(_ view: WKWebView) { signals[ObjectIdentifier(view)] = nil }

    /// Whether a question of the page (a confirm, a prompt) keeps its scripts from running.
    static func asks(_ view: WKWebView, _ asking: Bool) { signals[ObjectIdentifier(view)]?.asking = asking }

    /// How many of `name` ("up", "key", "input") the page has taken so far.
    static func count(_ view: WKWebView, _ name: String) async -> Int {
        signals[ObjectIdentifier(view)]?.count(name) ?? 0
    }

    /// Runs `code` in the input world, at most `within` (Constitution II: a page held on a
    /// dialog never answers).
    static func evaluate(
        _ view: WKWebView, _ code: String, within: Duration = .seconds(5), in world: WKContentWorld = world
    ) async -> String? {
        let answered = asked(view)
        return await Deadline.first(within: within) { @MainActor @Sendable in
            await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
                view.evaluateJavaScript(code, in: nil, in: world) { result in
                    answered()
                    switch result {
                    case .success(let value):
                        c.resume(returning: (value as? String) ?? (value as? NSNumber)?.stringValue)
                    case .failure: c.resume(returning: nil)
                    }
                }
            }
        }
    }

    /// Waits until the page has taken more of `name` than `before`, at most `within` (FR-485),
    /// woken by what it told Latchkey (no script runs in the page, nothing looks again and
    /// again). A page that never gets the event (a disabled button takes none) costs that wait
    /// once. Answers whether it came.
    @discardableResult
    static func wait(
        _ view: WKWebView, _ name: String, after before: Int, within: Duration = stepLimit
    ) async -> Bool {
        guard let signal = signals[ObjectIdentifier(view)] else { return false }
        await signal.until(within: within) { signal.count(name) > before || signal.strayed }
        return signal.count(name) > before
    }

    /// Where the last character went: the element's reference ("-" for one without) and the
    /// host of the frame it is in, as the frame's own address says (WebKit's, not the page's
    /// word); nil before any (spec 013 FR-1377).
    static func lastTarget(_ view: WKWebView) async -> (ref: String, host: String, type: String)? {
        signals[ObjectIdentifier(view)]?.target
    }

    /// Whether a key of this action came to another site's frame, which got nothing of it (FR-498).
    static func strayed(_ view: WKWebView) -> Bool { signals[ObjectIdentifier(view)]?.strayed ?? false }

    /// Whether the page took the last key (its keydown was cancelled).
    static func lastKeyTaken(_ view: WKWebView) async -> Bool {
        signals[ObjectIdentifier(view)]?.lastTaken ?? false
    }
}

/// What a page's input world told Latchkey (`RealInput.counter`): the trusted events taken, where
/// the last character went, and whether the page took the last key. Only that world can post
/// here (the handler is added to it alone), and anything not of the expected shape is dropped.
@MainActor
final class InputSignal {
    private var counts: [String: Int] = [:]
    private(set) var target: (ref: String, host: String, type: String)?
    /// Keys sent to the page (`RealInput.press`), to wait until it took them all.
    var sentKeys = 0
    /// The page waits for the answer to a question (`RealInput.asks`): it takes nothing until then.
    var asking = false { didSet { if asking { wake() } } }

    func clearTarget() { target = nil }
    /// A key is about to be pressed: `arrived` is about that one from here.
    func pressing() {
        arrivesAt = count("down") + (only == nil ? late : 0) + 1
        pressed += 1
        late += 1
    }
    var arrived: Bool { count("down") >= arrivesAt }
    /// How many presses must have been told for the last one to be among them.
    private var arrivesAt = 1
    private(set) var pressed = 0
    /// Presses that the page may still tell of: a page that stalled tells of an old key when it goes on, which
    /// must not count for a newer one. A frame that keys are for (`only`) was asked right before each, so it has none.
    private var late = 0
    /// The page answered something it was asked when `before` keys had been pressed (`RealInput.asked`).
    func answered(_ before: Int) { late = min(late, pressed - before) }
    /// The frame whose word counts, by WebKit's number for it: the page around another site's frame can take the
    /// focus right before a key, and tells of that key too.
    var only: UInt64? { didSet { elsewhere = false } }
    /// A key meant for that frame went to the page around it, or another frame.
    private(set) var elsewhere = false
    func restart() {
        sentKeys = count("key")
        strayed = false
    }
    /// Since the action began, a key came to a frame it wasn't for (`RealInput.counter`).
    private(set) var strayed = false
    private(set) var lastTaken = false

    func count(_ name: String) -> Int { counts[name] ?? 0 }

    /// Those waiting for something the page tells (`until`): what each waits for, its answer,
    /// and its timer, ended with it.
    private var waiters: [Int: (met: () -> Bool, done: (Bool) -> Void, timer: Task<Void, Never>?)] = [:]
    private var nextWaiter = 0

    /// Answers true as soon as `met` holds, checked again only when the page tells Latchkey of
    /// an event; false after `within` (Constitution II) or when the waiting task is cancelled.
    /// Nothing runs while waiting: a busy main thread is left to the pages (spec 005 FR-485).
    @discardableResult
    func until(within: Duration, _ met: @escaping () -> Bool) async -> Bool {
        if met() { return true }
        let id = nextWaiter
        nextWaiter += 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                // Holds this signal until the limit, so a waiter is always answered.
                let timer = Task { @MainActor in
                    try? await Task.sleep(for: within)
                    self.finish(id, false)
                }
                waiters[id] = (met, { c.resume(returning: $0) }, timer)
                if Task.isCancelled { finish(id, false) }
            }
        } onCancel: {
            Task { @MainActor in self.finish(id, false) }
        }
    }

    /// Wakes the waiters whose condition now holds.
    func wake() {
        for (id, w) in waiters where w.met() { finish(id, true) }
    }

    private func finish(_ id: Int, _ answer: Bool) {
        guard let w = waiters.removeValue(forKey: id) else { return }
        w.timer?.cancel()
        w.done(answer)
    }

    /// `frame`: WebKit's number for the frame that tells it; 0 when WebKit gives none, which counts as the one meant.
    func received(_ body: Any, host: String, frame: UInt64 = 0) {
        guard let o = body as? [String: Any], let k = o["k"] as? String else { return }
        let meant = only == nil || frame == 0 || frame == only
        switch k {
        case "up":
            counts[k, default: 0] += 1
        case "down":
            late = max(0, late - 1)
            if meant { counts[k, default: 0] += 1 } else { elsewhere = true }
        case "input":  // not `elsewhere`: a page's own `execCommand` gives one too
            if meant { counts[k, default: 0] += 1 }
        case "key":
            counts[k, default: 0] += 1
            lastTaken = (o["p"] as? Bool) == true
        case "stray":
            strayed = true
        case "target":
            if let t = o["t"] as? String {
                target = (String(t.prefix(64)), host, String(((o["y"] as? String) ?? "").prefix(32)).lowercased())
            }
        default:
            return
        }
        wake()
    }

    final class Handler: NSObject, WKScriptMessageHandler {
        weak var signal: InputSignal?
        init(_ signal: InputSignal) { self.signal = signal }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated {
                signal?.received(
                    message.body, host: message.frameInfo.securityOrigin.host.lowercased(),
                    frame: OtherFrames.id(message.frameInfo))
            }
        }
    }
}

/// The never-shown window of a page of Latchkey's own browser (`LockedBrowser.holder`). It says
/// it is the key window only while Claude acts in the page (`active`, spec 005 FR-483), which is
/// what WebKit asks to count the page focused; AppKit never makes it key, it never comes
/// forward, and the app is never activated (Constitution IV). Why not always: while a password
/// field has the focus in a window that says it is key, WebKit turns on secure keyboard entry
/// for the whole Mac.
final class HolderWindow: NSWindow {
    var active = false {
        didSet {
            guard active != oldValue else { return }
            // WebKit reads isKeyWindow when its window's key notifications come; this window's
            // only (`object: self`).
            NotificationCenter.default.post(
                name: active ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification, object: self)
        }
    }
    override var isKeyWindow: Bool { active }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
