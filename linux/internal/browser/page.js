// What Latchkey runs in a page, in a JavaScript world of its own (Page.createIsolatedWorld): it
// shares the page's document but none of the page's functions, so a page can't change what these
// answer. Called with an operation's name and its arguments; answers JSON.
//
// read and the __lk functions are the Mac app's (macos/App/Browser/PageScripts.swift), so both
// machines list a page the same way: a fix to one goes into the other. Closed shadow roots are the server's alone.
(function (op, args) {
  // A cut is marked, so that Latchkey finds a piece of a hidden password beside it (hidden.go).
  function cut(t, most) { return t.length > most ? t.slice(0, most) + '\u2026' : t; }

  // The closed shadow roots of the page, by the element each is on: a script can't look for them, so
  // Latchkey hands them over before it reads (closed.go).
  function closed() { return window.__lkClosed || (window.__lkClosed = new WeakMap()); }

  function __lkAll(sel) {
    var out = [], roots = 0;
    (function walk(root) {
      if (++roots > 200) return;
      var all = root.querySelectorAll('*');
      for (var j = 0; j < all.length; j++) {
        var x = all[j];
        if (x.matches(sel)) out.push(x);
        var part = x.shadowRoot || closed().get(x);
        if (part) walk(part);
        // A frame of the same site, as its page shows it (a bank's sign-in form);
        // another site's frame can't be read and stays out.
        if (x.tagName === 'IFRAME' || x.tagName === 'FRAME') {
          var d = null;
          try { d = x.contentDocument; } catch (err) { d = null; }
          if (d && d.documentElement) walk(d);
        }
      }
    })(document);
    return out;
  }
  function __lkFrameText() {
    var t = '';
    var fs = __lkAll('iframe, frame');
    for (var j = 0; j < fs.length && j < 20; j++) {
      var d = null;
      try { d = fs[j].contentDocument; } catch (err) { d = null; }
      var r = fs[j].getBoundingClientRect();
      if (d && d.body && r.width > 0 && r.height > 0) t += '\n' + (d.body.innerText || '');
    }
    return t;
  }
  function __lkFind(sel) { return document.querySelector(sel) || __lkAll(sel)[0] || null; }
  // References live only in this isolated world and this document; the page never sees them.
  function refs() { return window.__latchkeyRefs || (window.__latchkeyRefs = new Map()); }
  function elementRefs() { return window.__latchkeyElementRefs || (window.__latchkeyElementRefs = new WeakMap()); }
  function refFor(e) {
    var r = elementRefs(), ref = r.get(e);
    if (!ref) { ref = 'e' + (window.__latchkeyNext || 1); window.__latchkeyNext = (window.__latchkeyNext || 1) + 1; r.set(e, ref); refs().set(ref, e); }
    return ref;
  }
  function byRef(ref) { var e = refs().get(ref); return e && e.isConnected ? e : null; }

  // The page's title, address, text and what can be acted on, each with a reference that stays on
  // the element.
  function read(offset, max) {
    var root = document.documentElement;
    // A page that writes itself anew has none for a moment.
    if (!root) return { title: document.title, url: location.href, total: 0, offset: 0, text: '', elements: [], unlisted: 0 };
    // A link with no address is a button by script (a bank's Sign Out).
    var sel = 'a[href], a:not([href]), button, input:not([type=hidden]), textarea, select, summary, [role=button], [role=link], [role=tab], [role=menuitem], [role=checkbox], [role=option], [contenteditable=true], [role=combobox], [role=listbox], [role=menu], [role=radio], [role=switch], [aria-haspopup]';
    var nodes = __lkAll(sel), out = [], listedEls = [];
    // What an open menu or dialog shows goes first, so the 400-item cap never hides it
    // (a shop's opened "You" menu with its Sign out).
    var opened = [];
    Array.prototype.slice.call(document.querySelectorAll('[aria-expanded=true][aria-controls]'), 0, 50).forEach(function (b) {
      (b.getAttribute('aria-controls') || '').split(/\s+/).slice(0, 4).forEach(function (id) {
        var t = id && document.getElementById(id);
        if (t) opened.push(t);
      });
    });
    Array.prototype.slice.call(document.querySelectorAll('[role=menu], [role=dialog], dialog[open], [popover]'), 0, 50).forEach(function (t) { opened.push(t); });
    function inOpened(x) { for (var k = 0; k < opened.length; k++) if (opened[k].contains(x)) return true; return false; }
    if (opened.length) nodes = nodes.filter(inOpened).concat(nodes.filter(function (x) { return !inOpened(x); }));
    var unlisted = 0;
    function shortText(x) { return cut((x.innerText || x.textContent || '').replace(/\s+/g, ' ').trim(), 40); }
    // What a collapsed button opens (aria-expanded false, aria-controls): GitHub's two-factor
    // "More options" list, hidden by its CSS, not a <details>.
    var collapsed = [];
    // At most 50, so a page with thousands can't make the reading slow.
    Array.prototype.slice.call(document.querySelectorAll('[aria-expanded=false][aria-controls]'), 0, 50).forEach(function (b) {
      (b.getAttribute('aria-controls') || '').split(/\s+/).slice(0, 4).forEach(function (id) {
        var t = id && document.getElementById(id);
        if (t && !t.contains(b)) collapsed.push({ button: b, body: t });
      });
    });
    for (var i = 0; i < nodes.length; i++) {
      if (out.length >= 400) { unlisted++; continue; }
      var e = nodes[i], r = e.getBoundingClientRect(), st = getComputedStyle(e);
      // A file field is listed also when the page hides it behind a button of its own (FR-437).
      var fileField = e.tagName === 'INPUT' && (e.type || '').toLowerCase() === 'file' && !e.disabled;
      // A link or button in a closed menu (a closed <details>, GitHub's "More options" with its
      // "SMS Code" link, 2026-11-22: never listed, so Claude couldn't click it) is listed, marked.
      var closedMenu = null, summaryText = '';
      if (e.tagName === 'A' || e.tagName === 'BUTTON') {
        var d = e.closest && e.closest('details:not([open])'), sum = d && d.querySelector('summary');
        if (d && !(sum && sum.contains(e))) { closedMenu = d; summaryText = sum ? shortText(sum) : ''; }
        else if (st.display === 'none' || st.visibility === 'hidden' || (r.width === 0 && r.height === 0)) {
          // Only what the page hides: a nav a hamburger "controls" but shows on a wide
          // window isn't a closed menu (review 2026-11-22).
          for (var k = 0; k < collapsed.length; k++) {
            if (collapsed[k].body.contains(e)) { closedMenu = collapsed[k].body; summaryText = shortText(collapsed[k].button); break; }
          }
        }
      }
      if (!fileField && !closedMenu && (st.display === 'none' || st.visibility === 'hidden' || (r.width === 0 && r.height === 0))) continue;
      // A link without an address and without words is an anchor, not a button.
      if (e.tagName === 'A' && !e.hasAttribute('href') && !(e.innerText || e.getAttribute('aria-label') || '').trim()) continue;
      var ref = refFor(e);
      var tag = e.tagName.toLowerCase(), type = (e.getAttribute('type') || 'text').toLowerCase();
      // A list's own text is its options' (WebKit on macOS 27), which would hide its label:
      // a list is named by its label, else by its options, below (FR-486a).
      var label = cut((e.getAttribute('aria-label') || (e.tagName === 'SELECT' ? '' : e.innerText) || e.getAttribute('placeholder') || e.getAttribute('title') || e.getAttribute('name') || e.getAttribute('alt') || (e.labels && e.labels.length ? e.labels[0].innerText : '') || '').replace(/\s+/g, ' ').trim(), 100);
      // A web component's button shows the text the page puts in the component (its slot),
      // not inside its shadow root (a shop's Submit: listed with no name).
      if (!label && e.getRootNode && e.getRootNode().host) {
        var slot = e.querySelector('slot'), host = e.getRootNode().host;
        var slotted = slot && slot.assignedNodes ? slot.assignedNodes({ flatten: true }).map(function (n) { return n.textContent || ''; }).join(' ') : '';
        label = cut((slotted || host.getAttribute('aria-label') || host.innerText || '').replace(/\s+/g, ' ').trim(), 100);
      }
      var kind = tag === 'a' ? 'link' : tag === 'input' ? ((type === 'submit' || type === 'button') ? 'button' : 'field:' + type) : tag === 'textarea' ? 'field:text' : tag === 'select' ? 'choice' : (e.getAttribute('role') || tag);
      if (!label && tag === 'input' && (type === 'submit' || type === 'button')) label = e.value || '';
      // A list's options, as its menu shows them: WebKit on macOS 26 gives a list no text
      // of its own (every list listed without a name).
      if (!label && tag === 'select') label = cut(Array.prototype.map.call(e.options, function (o) { return (o.text || '').trim(); }).join(' ').replace(/\s+/g, ' '), 100);
      var item = { ref: ref, kind: kind, label: label };
      if (tag === 'a' && e.hasAttribute('href')) item.href = e.href;
      if (type === 'checkbox' || type === 'radio') item.checked = e.checked;
      else if (tag === 'input' || tag === 'textarea') {
        var secret = type === 'password' || e.type === 'password' || /(^|\s)(current-password|new-password|one-time-code|cc-number|cc-csc)(\s|$)/i.test(e.getAttribute('autocomplete') || '');
        item.value = secret ? (e.value ? '(hidden)' : '') : cut(String(e.value || ''), 100);
      }
      else if (tag === 'select' && e.selectedIndex >= 0) item.value = e.options[e.selectedIndex].text;
      // A toggle's state as the page tells it (a shop's "Yes" button, 2026-11-22: only
      // aria-pressed changed, so a click that worked read as "nothing changed").
      var states = [];
      [['pressed', 'pressed', 'not pressed'], ['checked', 'checked', 'not checked'], ['selected', 'selected', 'not selected'], ['expanded', 'expanded', 'collapsed']].forEach(function (a) {
        var v = e.getAttribute('aria-' + a[0]);
        if (a[0] === 'checked' && item.checked !== undefined) return;
        if (v === 'true' || v === 'mixed') states.push(a[1]); else if (v === 'false') states.push(a[2]);
      });
      if (off(e) || e.getAttribute('aria-disabled') === 'true') states.push('disabled');
      else if (e.readOnly) states.push('read-only');
      if (states.length) item.state = states.join(', ');
      if (fileField && (st.display === 'none' || st.visibility === 'hidden' || r.width < 2 || r.height < 2)) item.label = (item.label ? item.label + ' ' : '') + '(hidden file field)';
      if (closedMenu) {
        if (!item.label) item.label = cut((e.textContent || '').replace(/\s+/g, ' ').trim(), 100);
        item.label += ' (in a closed menu' + (summaryText ? ' «' + summaryText + '»' : '') + ')';
      }
      // Under another element at its centre, as the page shows it: a mouse can't reach it
      // (Gmail draws its filter form twice, one copy over the other).
      // Checkboxes and radio buttons are often drawn over on purpose, so they aren't marked.
      var cx = r.left + r.width / 2, cy = r.top + r.height / 2;
      if (!fileField && !closedMenu && type !== 'checkbox' && type !== 'radio' && cx >= 0 && cy >= 0 && cx < innerWidth && cy < innerHeight) {
        // Inside a shadow root, its own elementFromPoint (the document's names the host).
        // In a frame, the frame's document (its coordinates are the frame's).
        var place = e.getRootNode && e.getRootNode().elementFromPoint ? e.getRootNode() : (e.ownerDocument || document);
        var over = place.elementFromPoint(cx, cy);
        if (over && over !== e && !e.contains(over) && !over.contains(e) && !(e.labels && Array.prototype.some.call(e.labels, function (l) { return l.contains(over); }))) item.label = (item.label ? item.label + ' ' : '') + '(under another element)';
      }
      out.push(item);
      listedEls.push(e);
    }
    // FR-486: what a person sees as something to click, though the page doesn't mark it a
    // control: drawn with the pointing-hand cursor where the element around it isn't, or
    // with a click handler of its own (a sign-in page's two role boxes). Not inside
    // a listed control, holding none; at most 100, from at most 3,000 elements looked at.
    if (document.body && typeof Set === 'function') {
      var mark = new Set(listedEls), all = document.body.getElementsByTagName('*'), looked = 0, extra = 0;
      var classState = /(^|[\s_-])(selected|active|checked)($|[\s_-])/i;
      for (var q = 0; q < all.length && looked < 3000 && extra < 100 && out.length < 400; q++) {
        var c = all[q];
        if (mark.has(c)) continue;
        looked++;
        var handler = typeof c.onclick === 'function';
        var cs = getComputedStyle(c);
        var pointer = cs.cursor === 'pointer' && !(c.parentElement && getComputedStyle(c.parentElement).cursor === 'pointer');
        if (!handler && !pointer) continue;
        if (cs.display === 'none' || cs.visibility === 'hidden') continue;
        var cr = c.getBoundingClientRect();
        if (cr.width === 0 || cr.height === 0) continue;
        var skip = false;
        for (var up = c.parentElement; up && !skip; up = up.parentElement) if (mark.has(up)) skip = true;
        for (var m = 0; m < listedEls.length && !skip; m++) if (c.contains(listedEls[m])) skip = true;
        if (skip) continue;
        var cref = refFor(c);
        var words = cut((c.innerText || c.getAttribute('aria-label') || c.getAttribute('title') || '').replace(/\s+/g, ' ').trim(), 100);
        if (!words) { var img = c.querySelector('img[alt]'); if (img) words = cut(img.getAttribute('alt').trim(), 100); }
        var citem = { ref: cref, kind: 'clickable', label: words };
        var cst = [];
        [['pressed', 'pressed', 'not pressed'], ['checked', 'checked', 'not checked'], ['selected', 'selected', 'not selected'], ['expanded', 'expanded', 'collapsed']].forEach(function (a) {
          var v = c.getAttribute('aria-' + a[0]);
          if (v === 'true' || v === 'mixed') cst.push(a[1]); else if (v === 'false') cst.push(a[2]);
        });
        var cls = typeof c.className === 'string' ? c.className : (c.getAttribute('class') || '');
        var said = classState.exec(cls);
        if (said && cst.indexOf(said[2].toLowerCase()) < 0) cst.push(said[2].toLowerCase());
        if (cst.length) citem.state = cst.join(', ');
        out.push(citem);
        listedEls.push(c);
        mark.add(c);
        extra++;
      }
    }
    // Parts of the page that scroll on their own (FR-435), at most 20.
    var boxes = document.body ? document.body.querySelectorAll('div, section, main, aside, nav, ul, ol, article, pre, table, tbody, form') : [];
    for (var j = 0, found = 0; j < boxes.length && found < 20 && out.length < 400; j++) {
      var b = boxes[j];
      if (b.scrollHeight <= b.clientHeight + 20 && b.scrollWidth <= b.clientWidth + 20) continue;
      var bs = getComputedStyle(b);
      if (!/(auto|scroll)/.test(bs.overflowY + ' ' + bs.overflowX) || bs.display === 'none' || bs.visibility === 'hidden' || b.clientHeight === 0) continue;
      var bref = refFor(b);
      out.push({ ref: bref, kind: 'scrollable', label: cut((b.getAttribute('aria-label') || b.innerText || '').replace(/\s+/g, ' ').trim(), 60) });
      found++;
    }
    var text = ((document.body && document.body.innerText) || '') + __lkFrameText();
    return { title: document.title, url: location.href, total: text.length, offset: offset, text: text.slice(offset, offset + max), elements: out, unlisted: unlisted, bars: offset ? 0 : bars() };
  }

  // How many loading bars a person sees in the window: boxes without words or pictures that pulse without end where content is to
  // come. Three or more with the same animation, or ones that the page calls so: a single ornament isn't one.
  function bars() {
    var count = 0;
    try {
      var kinds = new Map(), seen = new Set();
      document.getAnimations().slice(0, 400).forEach(function (a) {
        var e = a.effect && a.effect.target;
        if (!e || seen.has(e) || a.playState !== 'running' || a.effect.getComputedTiming().iterations !== Infinity) return;
        seen.add(e);
        var r = e.getBoundingClientRect();
        if (r.width < 24 || r.height < 8 || r.bottom <= 0 || r.right <= 0 || r.top >= innerHeight || r.left >= innerWidth) return;
        if (getComputedStyle(e).visibility !== 'visible') return;
        if (e.textContent.trim() || e.closest('svg') || e.matches('img, video, canvas, input, button') || e.querySelector('img, svg, video, canvas, input, button, iframe')) return;
        var kind = kinds.get(a.animationName) || { count: 0, named: false };
        kind.count++;
        kind.named = kind.named || /skeleton|shimmer|placeholder|loading/i.test((e.getAttribute('class') || '') + ' ' + (a.animationName || ''));
        kinds.set(a.animationName, kind);
      });
      kinds.forEach(function (k) { if (k.named || k.count > 2) count += k.count; });
    } catch (x) { return 0; }
    return count;
  }

  // How much the page has changed: loading state, changes counted since the first call, text length.
  function changes() {
    var w = window;
    if (!w.__lkChanges) {
      w.__lkChanges = 1;
      new MutationObserver(function (l) { w.__lkChanges += l.length; }).observe(document, { subtree: true, childList: true, characterData: true });
    }
    return document.readyState + '|' + w.__lkChanges + '|' + ((document.body && document.body.innerText) || '').length;
  }

  // Switched off by the page, by itself or with the group of fields it is in.
  function off(e) { return !!(e.matches && e.matches(':disabled')); }

  function describe(e) {
    var tag = e.tagName.toLowerCase(), type = tag === 'input' ? (e.type || 'text').toLowerCase() : '';
    return {
      found: true, tag: tag, type: type, editable: !!e.isContentEditable,
      disabled: off(e) || !!e.readOnly,
      autocomplete: (e.getAttribute('autocomplete') || '').toLowerCase(),
      length: 'value' in e && typeof e.value === 'string' ? e.value.length : 0
    };
  }

  // The element, scrolled into view, and its middle in the view of the document's own process
  // (frames of the same site are added up; a frame of another site is added by Latchkey).
  function locate(ref) {
    var e = byRef(ref);
    if (!e) return { found: false };
    var out = describe(e);
    e.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
    var r = e.getBoundingClientRect();
    // A link broken over two lines has its middle between them: press its first piece.
    var rects = e.getClientRects();
    if (rects.length > 1 && rects[0].width > 0 && rects[0].height > 0) r = rects[0];
    out.shown = r.width > 0 && r.height > 0;
    var x = r.left + r.width / 2, y = r.top + r.height / 2;
    var root = e.getRootNode && e.getRootNode().elementFromPoint ? e.getRootNode() : e.ownerDocument;
    var over = root.elementFromPoint(x, y);
    var label = e.labels && Array.prototype.some.call(e.labels, function (l) { return l.contains(over); });
    if (over && over !== e && !e.contains(over) && !over.contains(e) && !label) {
      out.over = cut((over.tagName.toLowerCase() + ' ' + (over.innerText || over.getAttribute('aria-label') || '')).replace(/\s+/g, ' ').trim(), 80);
    }
    for (var w = e.ownerDocument.defaultView; w && w !== window; w = w.parent) {
      var f = w.frameElement;
      if (!f) break;
      var fr = f.getBoundingClientRect();
      x += fr.left + f.clientLeft;
      y += fr.top + f.clientTop;
    }
    out.x = x;
    out.y = y;
    return out;
  }

  // Puts the keyboard in the field with all it holds selected, so typing replaces it. false when
  // the page gave the keyboard to something else.
  function focusAll(ref) {
    var e = byRef(ref);
    if (!e) return false;
    e.focus();
    var doc = e.ownerDocument;
    if (e.isContentEditable) {
      var range = doc.createRange();
      range.selectNodeContents(e);
      var s = doc.defaultView.getSelection();
      s.removeAllRanges();
      s.addRange(range);
    } else if (e.select) {
      e.select();
    }
    return holds(ref);
  }

  // Whether what is typed now goes into the element. Its document must have the keyboard too: the
  // page around a frame can take it while the frame's own element stays the active one.
  function holds(ref) {
    var e = byRef(ref);
    if (!e || !e.ownerDocument.hasFocus()) return false;
    // The element itself, not something in it: an editable text can hold another site's frame.
    return e.getRootNode().activeElement === e;
  }

  function focus(ref) {
    var e = byRef(ref);
    if (!e) return false;
    e.focus();
    return holds(ref);
  }

  // The document's own property, whatever the page calls its things: a form named activeElement hides the plain one.
  function own(proto, name, of) { return Object.getOwnPropertyDescriptor(proto, name).get.call(of); }

  // The innermost element that has the keyboard, as far as page.js can see: a closed shadow root that Latchkey
  // hasn't handed over isn't looked into, nor another site's frame: inside (closed.go) asks Chromium about both. null
  // when the keyboard isn't in this document or one it can read.
  function focused() {
    if (!Document.prototype.hasFocus.call(document)) return null;
    for (var e = own(Document.prototype, 'activeElement', document); e;) {
      var name = own(Element.prototype, 'localName', e), next, d = null;
      if (name === 'iframe' || name === 'frame' || name === 'object') {
        try { d = e.contentDocument; } catch (err) { d = null; }
      }
      if (d) {
        next = own(Document.prototype, 'activeElement', d) || own(Document.prototype, 'documentElement', d);
      } else {
        var part = own(Element.prototype, 'shadowRoot', e) || closed().get(e);
        next = part && own(ShadowRoot.prototype, 'activeElement', part);
      }
      if (!next) return e;
      e = next;
    }
    return document.documentElement;
  }

  // An element in a few words for a problem report: never what a field holds.
  function inWords(e) {
    if (!e || own(Node.prototype, 'nodeType', e) !== 1) return 'the document';
    function attribute(name) { return Element.prototype.getAttribute.call(e, name) || ''; }
    var tag = own(Element.prototype, 'localName', e), said = tag;
    ['type', 'id', 'name'].forEach(function (n) { if (attribute(n)) said += ' ' + n + '=' + cut(attribute(n), 60); });
    var label = attribute('aria-label');
    if (!label && (tag === 'button' || tag === 'a' || attribute('role') === 'button')) label = (own(Node.prototype, 'textContent', e) || '').replace(/\s+/g, ' ').trim();
    return label ? said + ' "' + cut(label, 60) + '"' : said;
  }

  // What has the keyboard, for an answer that says why an element doesn't.
  function keyboard() {
    var e = focused();
    return e ? inWords(e) + ' has it' : 'this page doesn\u2019t have it: another frame, or a window of the browser\u2019s, does';
  }

  // Tells Latchkey (record.go) of the clicks and keys that arrive in the document and in the one the element is in.
  function watch(ref) {
    var e = ref && byRef(ref), views = [window], second = 0, sent = 0, run = null;
    if (e) views.push(own(Document.prototype, 'defaultView', e.ownerDocument));
    function tell(kind, text) { // at most 50 a second: a page can move the keyboard as often as it likes
      var now = Math.floor(performance.now() / 1000);
      if (now !== second) { second = now; sent = 0; }
      if (++sent <= 50 && typeof window.__lkSaw === 'function') window.__lkSaw(JSON.stringify({ kind: kind, text: text }));
    }
    views.forEach(function (w) {
      if (!w || w.__lkWatched) return;
      w.__lkWatched = true;
      function on(kind, does) {
        w.addEventListener(kind, function (ev) { if (ev.isTrusted) does(ev, ev.composedPath()[0] || ev.target); }, { capture: true, passive: true });
      }
      on('click', function (ev, at) { run = null; tell('click', inWords(at) + ' got it'); });
      on('keydown', function (ev, at) {
        var typed = ev.key.length === 1 && !ev.ctrlKey && !ev.metaKey && !ev.altKey; // a character is never told
        if (typed && run === at) return;
        run = typed ? at : null;
        tell('key', (typed ? 'a character' : ev.key) + ' went to ' + inWords(at));
      });
      on('submit', function (ev, form) {
        var to = Element.prototype.getAttribute.call(form, 'action') || '';
        tell('submit', inWords(form) + ' is sent' + (to ? ' to ' + cut(to.split(/[?#]/)[0], 300) : ''));
      });
      on('invalid', function (ev, at) { tell('invalid', inWords(at) + ' isn\u2019t filled in as the form wants, so the form isn\u2019t sent'); });
      on('focus', function (ev, at) { tell('keyboard', at === w ? 'the page got it' : inWords(at) + ' got it'); });
      on('blur', function (ev, at) { if (at === w) tell('keyboard', 'the page lost it'); });
    });
    return true;
  }

  // Notes the document an element is in as it is pressed; standing says whether it is still there. Its
  // window is asked for by the prototype's own getter: a form named defaultView hides the plain one.
  function pressing(ref) {
    var e = byRef(ref), d = e && e.ownerDocument;
    window.__lkPress = d && { d: d, w: Object.getOwnPropertyDescriptor(Document.prototype, 'defaultView').get.call(d) };
    return !!d;
  }
  function standing() {
    var p = window.__lkPress;
    try { return !!p && !p.w.closed && p.w.document === p.d; } catch (err) { return false; }
  }

  function changed(e) {
    var W = e.ownerDocument.defaultView;
    e.dispatchEvent(new W.Event('input', { bubbles: true, composed: true }));
    e.dispatchEvent(new W.Event('change', { bubbles: true }));
  }

  // Sets a field no keyboard fills (a date, a colour, a slider), or empties one.
  function setValue(ref, value) {
    var e = byRef(ref);
    if (!e) return null;
    var W = e.ownerDocument.defaultView;
    var proto = e.tagName === 'TEXTAREA' ? W.HTMLTextAreaElement.prototype : W.HTMLInputElement.prototype;
    Object.getOwnPropertyDescriptor(proto, 'value').set.call(e, value);
    changed(e);
    return e.value;
  }

  // Chooses options of a list by their text or value.
  function choose(ref, wanted) {
    var e = byRef(ref);
    if (!e) return { error: 'missing' };
    if (e.tagName !== 'SELECT') return { error: 'not a list' };
    if (off(e)) return { error: 'off' };
    var tidy = function (s) { return String(s).replace(/\s+/g, ' ').trim().toLowerCase(); };
    var options = Array.prototype.slice.call(e.options), picked = [];
    if (wanted.length > 1 && !e.multiple) return { error: 'one only' };
    for (var i = 0; i < wanted.length; i++) {
      var want = tidy(wanted[i]);
      var hit = options.filter(function (o) { return tidy(o.text) === want; })[0] || options.filter(function (o) { return tidy(o.value) === want; })[0];
      if (!hit || hit.disabled) return { error: 'no option', option: wanted[i], options: options.slice(0, 50).map(function (o) { return o.text.trim(); }) };
      picked.push(hit);
    }
    options.forEach(function (o) { o.selected = picked.indexOf(o) >= 0; });
    changed(e);
    return { chosen: picked.map(function (o) { return o.text.trim(); }) };
  }

  function scroll(ref, direction, amount) {
    var e = ref ? byRef(ref) : (document.scrollingElement || document.documentElement);
    if (!e) return false;
    var page = !ref, h = page ? innerHeight : e.clientHeight, w = page ? innerWidth : e.clientWidth;
    var by = { down: [0, amount || h * 0.8], up: [0, -(amount || h * 0.8)], right: [amount || w * 0.8, 0], left: [-(amount || w * 0.8), 0] }[direction];
    if (by) e.scrollBy({ left: by[0], top: by[1], behavior: 'instant' });
    else e.scrollTo({ top: direction === 'top' ? 0 : e.scrollHeight, behavior: 'instant' });
    return true;
  }

  // The rest types and empties the owner's saved sign-ins.


  function typed() { return window.__lkTyped || (window.__lkTyped = []); }

  function seen(x) {
    var st = getComputedStyle(x);
    return !x.disabled && !x.readOnly && st.visibility !== 'hidden' && st.display !== 'none' && x.getClientRects().length > 0;
  }

  // The field is in a document of exactly this host over https: the page's, or a frame's in it.
  function onSite(x, host) {
    var l = x.ownerDocument.location;
    return location.protocol === 'https:' && location.hostname === host && !!l && l.protocol === 'https:' && l.hostname === host;
  }

  function kindOf(x) { return x.tagName === 'INPUT' ? (x.type || 'text').toLowerCase() : x.tagName.toLowerCase(); }

  // As the Mac's (SignInScripts.swift): a field marked or named for a code.
  function codeField(x) {
    var t = kindOf(x);
    if (['text', 'number', 'tel', 'password'].indexOf(t) < 0) return false;
    if (t === 'password' || x.maxLength === 1) return true;
    var words = [x.name, x.id, x.className, x.placeholder, x.getAttribute('aria-label'), x.getAttribute('autocomplete'), x.getAttribute('inputmode'), x.labels && x.labels.length ? x.labels[0].innerText : ''].join(' ');
    return /(one-time-code|numeric|\bcode|otp|one.?time|verif|passcode|\bpin\b|digit|2fa|mfa|two.?factor|token|security)/i.test(words);
  }

  function takes(x, kind) {
    var t = kindOf(x);
    if (x.tagName !== 'INPUT' || !seen(x)) return false;
    if (kind === 'password') return t === 'password' && x.maxLength !== 1;
    if (kind === 'user') return ['text', 'email', 'tel'].indexOf(t) >= 0;
    return codeField(x);
  }

  function same(a, b) {
    var squash = function (t) { return String(t).replace(/[\s.\-()]/g, '').toLowerCase(); };
    return squash(a) === squash(b);
  }

  // Types a saved user name, password or code into the field, or a code across its one-character
  // boxes. All in one run, so nothing of the page's can come between a check and the character it is
  // for: each goes only into a checked field, on the checked site, that has the focus at that moment.
  function fillSaved(ref, kind, value, host) {
    var e = byRef(ref);
    if (!e) return { step: 'missing' };
    if (!onSite(e, host)) return { step: 'wrongsite' };
    var is = kindOf(e) + (e.maxLength === 1 ? ' box' : '');
    if (!takes(e, kind)) return { step: 'notfield', is: is + (kind === 'code' && takes(e, 'user') ? ' (not a code)' : '') };
    var parts = [[e, value]];
    if (kind === 'code' && e.maxLength === 1) {
      var inputs = __lkAll('input').filter(seen), boxes = inputs.slice(inputs.indexOf(e)).filter(function (x) { return x.maxLength === 1 && codeField(x); }).slice(0, value.length);
      if (boxes.length < value.length) return { step: 'notfield', is: boxes.length + ' boxes for a ' + value.length + '-character code' };
      parts = boxes.map(function (b, i) { return [b, value[i]]; });
    }
    if (kind !== 'user') parts.forEach(function (p) { if (typed().indexOf(p[0]) < 0) typed().push(p[0]); });
    // Chromium may keep a page that is left, as it was, for Back. Its form is sent by then.
    e.ownerDocument.defaultView.addEventListener('pagehide', emptySaved, { once: true });
    for (var i = 0; i < parts.length; i++) {
      var x = parts[i][0], chars = Array.from(parts[i][1]);
      x.focus();
      x.select();
      for (var j = 0; j < chars.length; j++) {
        if (!x.isConnected || !onSite(x, host) || !takes(x, kind) || x.getRootNode().activeElement !== x) return { step: 'unheld' };
        var W = x.ownerDocument.defaultView, k = { key: chars[j], bubbles: true, composed: true, cancelable: true };
        var go = x.dispatchEvent(new W.KeyboardEvent('keydown', k));
        go = x.dispatchEvent(new W.KeyboardEvent('keypress', k)) && go;
        // A page that writes the character itself (an input mask) stops the key.
        if (go && x.isConnected && onSite(x, host) && takes(x, kind) && x.getRootNode().activeElement === x) x.ownerDocument.execCommand('insertText', false, chars[j]);
        x.dispatchEvent(new W.KeyboardEvent('keyup', k));
      }
    }
    var gone = parts.every(function (p) { return !p[0].isConnected; }); // the page went on by itself
    var held = parts.map(function (p) { return p[0].value; }).join('');
    // A page can spread a code typed into its first box over the boxes after it.
    if (!gone && !same(held, value) && kind === 'code' && parts.length === 1) {
      var all = __lkAll('input').filter(seen), row = all.slice(all.indexOf(e), all.indexOf(e) + value.length);
      if (row.length > 1 && row.every(codeField)) {
        row.forEach(function (b) { if (typed().indexOf(b) < 0) typed().push(b); });
        held = row.map(function (b) { return b.value; }).join('');
      }
    }
    return gone || same(held, value) ? { step: 'filled', boxes: parts.length } : { step: 'unheld' };
  }

  // Empties what fillSaved typed and every password field, so no script reads them afterwards.
  function emptySaved() {
    var set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
    __lkAll('input[type=password]').concat(typed()).forEach(function (e) { if (e.value) set.call(e, ''); });
    typed().length = 0;
    return true;
  }

  // Whether the page has a control turned off, and whether a field fillSaved typed into still holds something.
  function working(ref) {
    var e = byRef(ref);
    return { off: !!e && (off(e) || e.getAttribute('aria-disabled') === 'true'), held: typed().some(function (x) { return x.isConnected && !!x.value; }) };
  }

  // Where a press sends its form: a password goes nowhere over plain http.
  function sends(ref) {
    var e = byRef(ref);
    if (!e) return { found: false };
    var form = e.form || (e.closest && e.closest('form'));
    if (!form) return { found: true, safe: true };
    var own = e.getAttribute('formaction');
    var to = new URL(own || form.getAttribute('action') || '', e.ownerDocument.baseURI);
    return { found: true, safe: to.protocol !== 'http:' };
  }

  // Where the file is that a link, a picture or a video points to, or the document itself.
  function source(ref) {
    var e = ref ? byRef(ref) : null;
    if (ref && !e) return { found: false };
    if (!e) return { found: true, url: location.href };
    var a = e.closest('a[href], area[href]');
    return { found: true, url: (a && a.href) || e.currentSrc || (e.tagName === 'IMG' && e.src) || '' };
  }

  // Saves a file the page made itself (blob:, data:), as its own link would.
  function saveOwn(address) {
    var a = document.createElement('a');
    a.href = address;
    var own = __lkAll('a[download]').filter(function (x) { return x.href === address; })[0];
    a.download = own ? own.download : '';
    a.click();
    return true;
  }

  // Whether the document around this frame can read it, and so already lists what is in it.
  function joined() {
    try { return parent !== window && !!parent.document; } catch (err) { return false; }
  }

  // The element itself, for Chromium's own functions.
  if (op === 'element') return byRef(args[0]);
  if (op === 'focused') return focused();
  return JSON.stringify({ joined: joined, read: read, changes: changes, locate: locate, focus: focus, focusAll: focusAll, holds: holds, keyboard: keyboard, watch: watch, pressing: pressing, standing: standing, setValue: setValue, choose: choose, scroll: scroll, fillSaved: fillSaved, emptySaved: emptySaved, working: working, sends: sends, source: source, saveOwn: saveOwn, title: function () { return document.title; } }[op].apply(null, args));
})
