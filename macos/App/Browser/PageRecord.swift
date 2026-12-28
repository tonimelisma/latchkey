import Foundation
import WebKit

/// A running record of one page in Latchkey's own browser, for problem reports (spec 014
/// FR-1446; decided 2026-11-25: "Always record, memory only", "Hidden world"): the last `limit`
/// page loads, requests, uncaught errors, blocked content, and visibility
/// changes, and besides them the last `troubleLimit` of what went wrong. In memory only, never written to disk, gone 30 minutes after its page closes
/// (`OwnPages.keptFor`), and sent only inside a report (`ReportPart`). It records from a content world of its own, which the page can't see or
/// reach: no function of the page is replaced, so recording never changes how a site behaves.
@MainActor
final class PageRecord {
    nonisolated static let limit = 300
    /// How many events of things that went wrong are kept besides (FR-1446b).
    nonisolated static let troubleLimit = 200
    /// The longest text one event keeps (an error's stack, an address).
    nonisolated static let maxText = 2000

    struct Event: Codable, Sendable, Equatable {
        var time: String
        /// load, response, redirect, commit, finish, fail, request, error, blocked, visibility, ended
        /// (its web process).
        var kind: String
        var address: String?
        var method: String?
        var status: Int?
        var type: String?
        var ms: Int?
        var bytes: Int?
        var text: String?
    }

    private(set) var events: [Event] = []
    /// How many older events made room for newer ones.
    private(set) var dropped = 0
    private let now: @Sendable () -> Date

    init(now: @escaping @Sendable () -> Date = Date.init) { self.now = now }

    /// What the page asked the network for, told by WebKit (`PageRequests`).
    private(set) lazy var requests = PageRequests(self)

    /// Whether an event is of something that went wrong: a load or request refused or failed, an
    /// error, blocked content, the web process gone. These are kept apart from the rest, so a busy
    /// page's ordinary requests don't push them out (FR-1446b).
    nonisolated static func isTrouble(_ e: Event) -> Bool {
        if ["fail", "error", "blocked", "ended"].contains(e.kind) { return true }
        return (e.status ?? 0) >= 400 || (e.kind == "request" && (e.text ?? "").hasPrefix("failed"))
    }

    /// An event as a report may hold it: the address without its query's values, every text cut.
    nonisolated static func shown(_ e: Event) -> Event {
        var e = e
        e.address = e.address.map { shownAddress($0) }
        e.text = e.text.map { shownText($0) }
        e.type = e.type.map { String($0.prefix(40)) }
        e.method = e.method.map { String($0.prefix(16)) }
        return e
    }

    /// A text as a report may hold it: cut, and the addresses in it without their query, fragment,
    /// name or password (a page's own errors often quote the address that failed). One pass over the
    /// text, word by word: a page chooses it, and patterns over all of it could be made slow.
    nonisolated static func shownText(_ text: String) -> String {
        var out = ""
        var word = ""
        for c in text.prefix(maxText) {
            if c.isWhitespace || "\"'`<>".contains(c) {
                out += shownWord(word)
                out.append(c)
                word = ""
            } else {
                word.append(c)
            }
        }
        return out + shownWord(word)
    }

    /// One word of a text, without any address's name and password. After a slash (a web
    /// address, a path) everything from the first ? or # goes; elsewhere only what reads as ?name=value or
    /// #name=value, so code (a?.b, x ?? y) stays. A script's line and column after it (:12:34) stay,
    /// and what closes a bracket around it.
    private nonisolated static func shownWord(_ given: String) -> String {
        let parts = given.components(separatedBy: "://")
        let word = parts.enumerated().map { n, part in
            let host = part.prefix { !"/?#".contains($0) }
            guard n > 0, let at = host.lastIndex(of: "@") else { return part }
            return String(part[part.index(after: at)...])
        }.joined(separator: "://")
        let slash = word.firstIndex(of: "/")
        guard
            let cut = word.indices.first(where: { i in
                guard word[i] == "?" || word[i] == "#" else { return false }
                if let slash, i > slash { return true }
                // Names are short: looking no further keeps this one pass, and a longer one counts.
                let rest = word[word.index(after: i)...].prefix(64)
                let name = rest.prefix { $0.isLetter || $0.isNumber || "_-.%[]~&;+$!*,/|:@".contains($0) }
                guard let first = name.first, first != "." else { return false }
                if name.endIndex == rest.endIndex { return rest.count == 64 }
                return rest[name.endIndex] == "=" && !rest[name.endIndex...].hasPrefix("==")
            })
        else { return word }
        var tail = word[word.index(after: cut)...]
        let closing = String(tail.reversed().prefix { ").,;]".contains($0) }.reversed())
        tail = tail.dropLast(closing.count)
        let numbers = tail.split(separator: ":", omittingEmptySubsequences: false).suffix(2)
        let place =
            numbers.count == 2 && tail.filter { $0 == ":" }.count >= 2
                && numbers.allSatisfy { (1...7).contains($0.count) && $0.allSatisfy(\.isNumber) }
            ? ":" + numbers.joined(separator: ":") : ""
        return word[...cut] + "…" + place + closing
    }

    /// The record for a report: its events, then the requests that have no end so far.
    var reported: [Event] { events + requests.unanswered().map { Self.shown($0) } }

    /// An event that came too fast after others to be kept.
    func skipped() { dropped += 1 }

    func add(_ e: Event) {
        let e = Self.shown(e)
        events.append(e)
        let trouble = Self.isTrouble(e)
        counts[trouble, default: 0] += 1
        if counts[trouble]! > (trouble ? Self.troubleLimit : Self.limit),
            let oldest = events.firstIndex(where: { Self.isTrouble($0) == trouble })
        {
            events.remove(at: oldest)
            counts[trouble]! -= 1
            dropped += 1
        }
    }

    /// How many events are of trouble, and how many are not.
    private var counts: [Bool: Int] = [:]

    /// Values Claude typed into this page's password and code fields: never sent, only given to
    /// the relay so it blanks them wherever they appear in a report (FR-1448).
    private(set) var secrets: [String] = []

    /// The newest 50 stay: a full list drops its oldest, so the latest password is always known.
    func typedSecret(_ value: String) {
        guard !value.isEmpty, !secrets.contains(value) else { return }
        secrets.append(value)
        if secrets.count > 50 { secrets.removeFirst(secrets.count - 50) }
    }

    /// The page closed: nothing stays (FR-1446).
    func clear() {
        events = []
        counts = [:]
        requests.clear()
        dropped = 0
        secrets = []
    }

    /// Asks whether the field Claude names is one for a secret (a password, a one-time code, a card
    /// number or its security code), as the page listing decides (PageScripts.read); "yes" or
    /// "no". The reference is passed as JSON.
    nonisolated static func secretField(_ ref: String) -> String {
        let quoted = (try? String(decoding: JSONEncoder().encode(ref), as: UTF8.self)) ?? "\"\""
        return """
            (() => {
              const ref = \(quoted);
              const find = (root) => {
                const e = root.querySelector('[data-latchkey="' + CSS.escape(ref) + '"]');
                if (e) return e;
                for (const el of root.querySelectorAll('*')) {
                  if (el.shadowRoot) { const f = find(el.shadowRoot); if (f) return f; }
                }
                return null;
              };
              const e = find(document);
              if (!e) return 'missing';  // in a closed shadow root, which this world doesn't see
              const t = (e.getAttribute('type') || '').toLowerCase();
              const auto = e.getAttribute('autocomplete') || '';
              return t === 'password' || e.type === 'password'
                || /(^|\\s)(current-password|new-password|one-time-code|cc-number|cc-csc)(\\s|$)/i.test(auto)
                ? 'yes' : 'no';
            })()
            """
    }

    func time() -> String { Self.iso.string(from: now()) }

    /// A moment as the report writes it (UTC, milliseconds).
    nonisolated static func iso8601(_ d: Date) -> String { iso.string(from: d) }

    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// A request's address with its query values left out (names kept), so sign-in links, tokens
    /// and ids in addresses don't go into a report; cut to `maxText`.
    nonisolated static func shownAddress(_ address: String) -> String {
        // Cut before it is taken apart: a page can ask for addresses of many megabytes.
        let address = String(address.prefix(maxText))
        guard var c = URLComponents(string: address) else {
            // Not readable as an address: only what comes before its query or fragment.
            let cut = address.firstIndex { $0 == "?" || $0 == "#" }.map { String(address[..<$0]) } ?? address
            return String(cut.prefix(maxText))
        }
        if let items = c.queryItems, !items.isEmpty {
            c.queryItems = items.map { URLQueryItem(name: $0.name, value: $0.value == nil ? nil : "…") }
        }
        c.fragment = nil
        c.user = nil
        c.password = nil
        return String((c.string ?? address).prefix(maxText))
    }

    // MARK: the hidden world

    /// The world the recorder runs in, apart from the page's own.
    static let world = WKContentWorld.world(name: "latchkey-record")
    nonisolated static let handlerName = "latchkeyRecord"

    /// Watches the page from the hidden world: errors, failed promises, blocked content,
    /// visibility; with `requests`, also the page's timing entries (without a status, which WebKit
    /// doesn't give there), for a macOS without `PageRequests`. Nothing here touches the page's
    /// own objects.
    nonisolated static func recorder(requests: Bool) -> String {
        let timing =
            requests
            ? """
            try {
              new PerformanceObserver((list) => {
                for (const r of list.getEntries()) {
                  post({kind: 'request', address: cut(r.name), type: cut(r.initiatorType),
                        ms: Math.round(r.duration) || 0, bytes: r.transferSize || 0});
                }
              }).observe({type: 'resource', buffered: true});
            } catch (_) {}
            """ : ""
        return """
            (() => {
              // At most 50 events a second, and only the browser's own events, not ones the page made up
              // (dispatchEvent): a page can't flood the app or write the record (security review 2026-11-25).
              let second = 0, sent = 0;
              const post = (e) => {
                const now = Math.floor(performance.now() / 1000);
                if (now !== second) { second = now; sent = 0; }
                if (++sent > 50) return;
                try { window.webkit.messageHandlers.\(handlerName).postMessage(e); } catch (_) {}
              };
              const cut = (s) => { s = String(s == null ? '' : s); return s.length > \(maxText) ? s.slice(0, \(maxText)) : s; };
              \(timing)
              addEventListener('error', (e) => {
                if (!e.isTrusted) return;
                if (e instanceof ErrorEvent) {
                  post({kind: 'error', text: cut(e.message), address: cut(e.filename), type: 'line ' + (e.lineno || 0)});
                } else if (e.target && e.target !== window) {
                  const t = e.target;
                  post({kind: 'error', text: 'failed to load', type: cut(t.tagName || ''), address: cut(t.currentSrc || t.src || t.href || '')});
                }
              }, true);
              // WebKit doesn't mark this event as its own (isTrusted is false, macOS 27.2), so a page can
              // make one up, as it can throw any error: only text is kept, within the limits above.
              // Only a reason that is text, or an error's own message when it is plain text, is read: no
              // getter or method of the page's runs. (A reason the page wraps in a Proxy could notice, as
              // it does WebKit's own reading of it.)
              addEventListener('unhandledrejection', (e) => {
                let text = 'a failed promise';
                try {
                  const r = e.reason;
                  if (typeof r === 'string') text = r;
                  else if (r && typeof r === 'object') {
                    const d = Object.getOwnPropertyDescriptor(r, 'message');
                    if (d && typeof d.value === 'string') text = d.value;
                  }
                } catch (_) {}
                post({kind: 'error', text: cut(text), type: 'promise'});
              });
              document.addEventListener('securitypolicyviolation', (e) => {
                if (!e.isTrusted) return;
                post({kind: 'blocked', text: cut(e.violatedDirective), address: cut(e.blockedURI)});
              });
              document.addEventListener('visibilitychange', (e) => {
                if (e.isTrusted) post({kind: 'visibility', text: document.visibilityState});
              });
            })();
            """
    }

    /// Puts the recorder into a page's configuration, before its view is made.
    func install(in config: WKWebViewConfiguration) {
        let content = config.userContentController
        content.addUserScript(
            WKUserScript(
                source: Self.recorder(requests: !PageRequests.available), injectionTime: .atDocumentStart,
                forMainFrameOnly: true, in: Self.world))
        content.add(Handler(self), contentWorld: Self.world, name: Self.handlerName)
    }

    /// One message from the recorder; anything not of its shape is dropped.
    func received(_ body: Any) {
        guard let o = body as? [String: Any], let kind = o["kind"] as? String,
            ["request", "error", "blocked", "visibility"].contains(kind)
        else { return }
        func int(_ k: String) -> Int? {
            guard let n = o[k] as? NSNumber else { return nil }
            let d = n.doubleValue
            return d.isFinite && abs(d) < 1e12 ? Int(d) : nil
        }
        let status = int("status")
        add(
            Event(
                time: time(), kind: kind, address: o["address"] as? String, status: status == 0 ? nil : status,
                type: o["type"] as? String, ms: int("ms"), bytes: int("bytes"), text: o["text"] as? String))
    }

    /// A page load the browser starts (from its navigation delegate): its method and address.
    func loading(_ request: URLRequest, mainFrame: Bool) {
        if mainFrame { requests.pageStarts() }
        add(
            Event(
                time: time(), kind: "load", address: request.url?.absoluteString, method: request.httpMethod,
                type: mainFrame ? "page" : "frame"))
    }

    /// A page load's answer: its status.
    func answered(_ response: URLResponse, mainFrame: Bool) {
        add(
            Event(
                time: time(), kind: "response", address: response.url?.absoluteString,
                status: (response as? HTTPURLResponse)?.statusCode, type: mainFrame ? "page" : "frame",
                text: response.mimeType))
    }

    /// Hands the recorder's messages to the record; holds it weakly (the content controller
    /// holds this handler for as long as the view lives).
    private final class Handler: NSObject, WKScriptMessageHandler {
        weak var record: PageRecord?
        init(_ record: PageRecord) { self.record = record }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            // Only the recorder's own world can post here: the handler is added to that world alone,
            // so the page's world has no such handler.
            MainActor.assumeIsolated { record?.received(message.body) }
        }
    }

    // MARK: the snapshot (FR-1447)

    /// The page as it is, read in the hidden world: address, title, source with every field's
    /// value blanked (hidden fields too; button labels stay), visibility, focus, sizes.
    nonisolated static let snapshot = snapshotScript(requests: false)

    /// The same for a Safari tab, read with one script, with the page's own list of requests
    /// (its resource timing entries), as no recorder runs there (FR-1447).
    nonisolated static let safariSnapshot = snapshotScript(requests: true)

    nonisolated private static func snapshotScript(requests: Bool) -> String {
        let list =
            requests
            ? "requests: performance.getEntriesByType('resource').slice(-\(limit)).map((r) => ({address: r.name, "
                + "type: r.initiatorType, ms: Math.round(r.duration) || 0, "
                + "bytes: r.transferSize || 0, time: Number.isFinite(performance.timeOrigin + r.startTime) ? new Date(performance.timeOrigin + r.startTime).toISOString() : null})),"
            : ""
        // The page's stored keys with their sizes, never a value (FR-1447): only for Latchkey's own
        // browser, whose storage is Claude's; an owner's Safari tab keeps its storage to itself.
        let stored =
            requests
            ? ""
            // Each read is caught on its own (a page that may not use storage throws on reaching it),
            // and a key is cut by characters, not UTF-16 units (half an emoji isn't valid JSON for
            // the app): either lost the whole snapshot (security review 2026-11-29).
            : "storage: (() => { const keys = (name) => { try { const s = window[name]; const out = []; "
                + "for (let i = 0; i < s.length && out.length < 100; i++) { const k = String(s.key(i)); "
                + "out.push({key: Array.from(k.slice(0, 200)).slice(0, 100).join(''), "
                + "size: (s.getItem(k) || '').length}); } "
                + "return out.sort((a, b) => a.key < b.key ? -1 : a.key > b.key ? 1 : 0); "
                + "} catch (e) { return 'unreadable (' + String((e && e.name) || 'error').slice(0, 40) + ')'; } }; "
                + "return {local: keys('localStorage'), session: keys('sessionStorage')}; })(),"
        return """
            (() => {
              let source = '';
              const root = document.documentElement;
              if (root) {
                const c = root.cloneNode(true);
                for (const el of c.querySelectorAll('input')) {
                  const t = (el.getAttribute('type') || '').toLowerCase();
                  if (!['submit', 'button', 'reset', 'image'].includes(t)) el.setAttribute('value', '');
                }
                for (const el of c.querySelectorAll('textarea')) el.textContent = '';
                for (const el of c.querySelectorAll('[contenteditable]')) el.textContent = '';
                // Inline scripts and data blocks hold a page's state (tokens, the account's details): their
                // bodies go, their addresses stay. Token-like attributes and meta values are blanked.
                for (const el of c.querySelectorAll('script:not([src])')) el.textContent = '';
                for (const el of c.querySelectorAll('meta[content]')) {
                  if (/csrf|token|nonce|session|key/i.test(el.getAttribute('name') || el.getAttribute('property') || '')) {
                    el.setAttribute('content', '');
                  }
                }
                for (const el of c.querySelectorAll('*')) {
                  for (const a of Array.from(el.attributes)) {
                    if (/csrf|token|nonce|secret|session/i.test(a.name)) el.setAttribute(a.name, '');
                  }
                }
                source = '<!doctype html>\\n' + c.outerHTML;
              }
              return JSON.stringify({address: location.href, title: document.title, source: source, \(list) \(stored)
                visibility: document.visibilityState, hidden: document.hidden, focus: document.hasFocus(),
                animations: (() => { try { const n = {}; for (const a of document.getAnimations()) n[a.playState] = (n[a.playState] || 0) + 1; return n; } catch (e) { return 'unreadable'; } })(),
                window: innerWidth + 'x' + innerHeight, screen: screen.width + 'x' + screen.height});
            })()
            """
    }

    /// A Safari tab's requests from its own timing list, as a report keeps them (FR-1447): the
    /// snapshot runs in the page's world, so only the known fields are kept and every string is
    /// cut (security review 2026-12-02: a page can make any of them as long as it likes).
    nonisolated static func safariRecord(_ requests: JSONValue?) -> JSONValue? {
        guard case .array(let rs)? = requests else { return nil }
        return .array(
            rs.prefix(limit).map { r in
                guard case .object(let given) = r else { return .null }
                var e: [String: JSONValue] = ["kind": .string("request")]
                for k in ["ms", "bytes"] {
                    if case .number? = given[k] { e[k] = given[k] }
                }
                for k in ["type", "time"] {
                    if case .string(let s)? = given[k] { e[k] = .string(String(s.prefix(40))) }
                }
                if case .string(let a)? = given["address"] { e["address"] = .string(shownAddress(a)) }
                return .object(e)
            })
    }

    /// The page's animations counted by state, as a report keeps them (FR-1447): only the four
    /// states WebKit has, each with a count. In a Safari tab the snapshot runs in the page's own
    /// world, where a page can make `getAnimations` answer any keys of any length; kept as they
    /// came, they could push the rest of the report out (security review 2026-12-02).
    nonisolated static func animations(_ v: JSONValue?) -> JSONValue? {
        guard let v else { return nil }
        let states: Set = ["idle", "running", "paused", "finished"]
        guard case .object(let o) = v,
            o.allSatisfy({ k, n in
                if case .number = n { return states.contains(k) }
                return false
            })
        else { return .string("unreadable") }
        return v
    }

    /// Counts the animation frames the page draws and the ticks of a 0 ms timer in half a second,
    /// as "frames,ticks" (an async function body). A page can draw while its timers crawl (FR-467a).
    nonisolated static let frames = """
        return await new Promise((done) => {
          let n = 0, ticks = 0; const t0 = performance.now();
          const f = () => { n++; if (performance.now() - t0 < 500) requestAnimationFrame(f); };
          requestAnimationFrame(f);
          const timer = setInterval(() => { if (performance.now() - t0 < 500) ticks++; }, 0);
          setTimeout(() => { clearInterval(timer); done(n + ',' + ticks); }, 600);
        });
        """

    /// The longest page source a report holds; the relay cuts more when a report is too large.
    nonisolated static let maxSource = 1_500_000
}
