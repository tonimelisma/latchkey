import Foundation
import WebKit

/// What a page of Latchkey's own browser asks the network for, as WebKit's own loader tells it:
/// each request's method, kind, status and how it ended (spec 014 FR-1446a, ADR 0243). The page's
/// own timing list has no status in WebKit, so a refused request looked like any other (problem
/// report 2026-12-21). Nothing in the page is asked or replaced, so it can't tell.
///
/// WebKit's name for this has no public counterpart (`_setResourceLoadDelegate:`); on a macOS
/// without it, `PageRecord`'s recorder lists the requests from the page's timing entries instead.
/// Never read: request or response bodies, headers other than the type and length WebKit gives.
@MainActor
final class PageRequests: NSObject {
    private static let setter = Selector(("_setResourceLoadDelegate:"))
    static let available = WKWebView.instancesRespond(to: setter)

    private struct Waiting {
        let address: String?
        let method: String?
        let type: String
        let time: String
        let started: ContinuousClock.Instant
    }

    private weak var record: PageRecord?
    /// Requests sent whose end WebKit hasn't told, by its number for each.
    private var waiting: [UInt64: Waiting] = [:]
    nonisolated static let waitingLimit = 200
    private var pageStarted = ContinuousClock.now

    init(_ record: PageRecord) { self.record = record }

    /// WebKit keeps its delegate weakly: `PageRecord` holds this one.
    func watch(_ view: WKWebView) {
        guard Self.available else { return }
        view.perform(Self.setter, with: self)
    }

    /// A new page's load started, then took the old page's place: what the old one still waited
    /// for isn't the new one's.
    func pageStarts() { pageStarted = .now }
    func pageShown() { waiting = waiting.filter { $0.value.started >= pageStarted } }
    func clear() { waiting = [:] }

    /// The page's requests without an end so far, oldest first. WebKit doesn't tell of one the page
    /// itself gave up, so they aren't said to be waiting still.
    func unanswered() -> [PageRecord.Event] {
        waiting.values.sorted { $0.started < $1.started }.map {
            PageRecord.Event(
                time: $0.time, kind: "request", address: $0.address, method: $0.method, type: $0.type,
                ms: Self.ms(since: $0.started), text: "no answer yet, or given up by the page")
        }
    }

    /// Whether a script's request to `host` that began since then has no end so far.
    func waits(for host: String, since: ContinuousClock.Instant) -> Bool {
        waiting.values.contains {
            $0.started >= since && ["fetch", "xmlhttprequest"].contains($0.type)
                && $0.address.flatMap { URL(string: $0)?.host() } == host
        }
    }

    /// A request of the page's own scripts to its site without an end so far.
    struct Open: Equatable {
        let method: String
        /// Host and path, never the query: it may hold a token.
        let to: String
        let asked: Duration
    }

    /// What the page's scripts asked its own site (of `host`) for less than `within` ago and that has no end so
    /// far, oldest first (FR-499). Older ones are left out: WebKit doesn't tell of one the page gave up, and some
    /// sites keep one open for news. An ad's or a counter's request says nothing about the page.
    func open(toSiteOf host: String, within: Duration) -> [Open] {
        let now = ContinuousClock.now
        let site = PublicSuffix.registrable(host)
        return waiting.values
            .filter { now - $0.started < within && ["fetch", "xmlhttprequest"].contains($0.type) }
            .sorted { $0.started < $1.started }
            .compactMap { w in
                guard let address = w.address.flatMap({ URLComponents(string: $0) }), let to = address.host,
                    PublicSuffix.registrable(to) == site
                else { return nil }
                return Open(
                    method: w.method ?? "GET", to: Self.shown(to, address.percentEncodedPath), asked: now - w.started)
            }
    }

    /// Host and path as Latchkey says them in a sentence of its own: no bracket of the page's can seem to end it,
    /// and a long path is cut at a whole part, so a password's beginning never stands there without its end
    /// (`HiddenSecrets` blanks whole ones).
    private static func shown(_ host: String, _ path: String) -> String {
        let whole = host + path.replacing("(", with: "%28").replacing(")", with: "%29")
        guard whole.count > 200 else { return whole }
        let cut = whole.prefix(200)
        return "\(cut[..<(cut.lastIndex(of: "/") ?? cut.startIndex)])/…"
    }

    // MARK: WebKit's calls

    @objc(webView:resourceLoad:didSendRequest:)
    func sent(_ view: WKWebView, load: NSObject, request: NSURLRequest) {
        guard let info = Info(load), info.inPage, !info.isDocument else { return }
        // A redirect's next request comes under the same number: the first one counts.
        guard waiting[info.id] == nil else { return }
        wait(info.id, address: request.url?.absoluteString, method: request.httpMethod, type: info.type)
    }

    /// Whether another request may be recorded now: at most `perSecond` that came fine and as many
    /// that didn't, so a flood of them can't take the app's main thread, and a busy page's ordinary
    /// ones never cost a refused one its place; the rest are counted as dropped.
    func mayRecord(trouble: Bool) -> Bool {
        if ContinuousClock.now - second >= .seconds(1) { (second, inSecond) = (.now, [:]) }
        inSecond[trouble, default: 0] += 1
        guard inSecond[trouble]! > Self.perSecond else { return true }
        record?.skipped()
        return false
    }
    nonisolated static let perSecond = 100
    private var second = ContinuousClock.now
    private var inSecond: [Bool: Int] = [:]

    /// Keeps a request until its end, cut (what a report may hold of it: `PageRecord.shown`).
    /// With `waitingLimit` kept, the oldest makes room: one the page gave up never gets an end.
    func wait(_ id: UInt64, address: String?, method: String?, type: String) {
        if waiting.count >= Self.waitingLimit, let oldest = waiting.min(by: { $0.value.started < $1.value.started }) {
            waiting[oldest.key] = nil
        }
        waiting[id] = Waiting(
            address: address.map { String($0.prefix(PageRecord.maxText)) },
            method: method.map { String($0.prefix(16)) },
            type: type, time: record?.time() ?? "", started: .now)
    }

    @objc(webView:resourceLoad:didCompleteWithError:response:)
    func ended(_ view: WKWebView, load: NSObject, error: NSError?, response: URLResponse?) {
        guard let info = Info(load), !info.isDocument else { return }  // pages and frames: the record's own loads
        let sent = waiting.removeValue(forKey: info.id)
        let status = (response as? HTTPURLResponse)?.statusCode
        // Domain and code only: an error's message may hold the address.
        let failure = error.map { $0.domain.isEmpty ? "failed" : "failed: \($0.domain) \($0.code)" }
        let event = PageRecord.Event(
            time: sent?.time ?? record?.time() ?? "", kind: "request",
            // The address the page asked for: a redirect's may carry a token in its path.
            address: sent?.address ?? (info.address ?? response?.url)?.absoluteString,
            method: sent?.method ?? info.method,
            status: status, type: info.inPage ? info.type : "\(info.type) in a frame",
            ms: sent.map { Self.ms(since: $0.started) },
            bytes: response.flatMap { $0.expectedContentLength >= 0 ? Int($0.expectedContentLength) : nil },
            text: failure ?? response?.mimeType)
        // Other sites' frames (ads, mostly) and pictures that came fine say nothing about what broke.
        let trouble = PageRecord.isTrouble(event)
        guard trouble || (info.inPage && !info.isPicture), mayRecord(trouble: trouble) else { return }
        record?.add(event)
    }

    private static func ms(since: ContinuousClock.Instant) -> Int {
        let d = (ContinuousClock.now - since).components
        return Int(d.seconds) * 1000 + Int(d.attoseconds / 1_000_000_000_000_000)
    }

    /// WebKit's description of one load, read only through what it answers to: a value a later
    /// macOS drops leaves its part out.
    private struct Info {
        let id: UInt64
        let kind: Int?
        let inPage: Bool
        let address: URL?
        let method: String?

        init?(_ load: NSObject) {
            func value(_ name: String) -> Any? {
                load.responds(to: Selector((name))) ? load.value(forKey: name) : nil
            }
            guard let id = (value("resourceLoadID") as? NSNumber)?.uint64Value else { return nil }
            self.id = id
            kind = (value("resourceType") as? NSNumber)?.intValue
            inPage = value("parentFrame") == nil
            address = value("originalURL") as? URL
            method = value("originalHTTPMethod") as? String
        }

        var isDocument: Bool { kind == 3 }
        var isPicture: Bool { kind == 4 || kind == 6 }
        /// WebKit's numbers, each seen in a run on macOS 27.2 (`PageRequestTests` pins them).
        var type: String {
            switch kind {
            case 1: "beacon"
            case 3: "document"
            case 4: "image"
            case 5: "fetch"
            case 6: "font"
            case 10: "script"
            case 11: "stylesheet"
            case 12: "xmlhttprequest"
            default: "other"
            }
        }
    }
}
