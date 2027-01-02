import Foundation
import Network
import Testing
import WebKit

@testable import Latchkey

/// A server that answers by path, for pages that ask for more than themselves.
final class PathServer: @unchecked Sendable {
    struct Answer: Sendable {
        var status = 200
        var type = "text/html; charset=utf-8"
        var body = ""
        var headers = ""
        var after: Duration = .zero
        /// Takes the request and never answers it.
        var silent = false
    }

    private let listener: NWListener
    private let lock = NSLock()
    private var held: [NWConnection] = []
    private(set) var port: UInt16 = 0
    var base: String { "http://127.0.0.1:\(port)" }

    private init(_ listener: NWListener) { self.listener = listener }

    static func start(_ answer: @escaping @Sendable (String) -> Answer) async throws -> PathServer {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let server = PathServer(try NWListener(using: params))
        server.listener.newConnectionHandler = { @Sendable connection in
            server.lock.withLock { server.held.append(connection) }
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { @Sendable data, _, _, _ in
                let line = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ")
                let a = answer(line.count > 1 ? String(line[1]) : "/")
                if a.silent { return }
                let head =
                    "HTTP/1.1 \(a.status) X\r\nContent-Type: \(a.type)\r\nContent-Length: \(a.body.utf8.count)\r\n\(a.headers)Connection: close\r\n\r\n"
                Task {
                    try? await Task.sleep(for: a.after)
                    connection.send(
                        content: Data((head + a.body).utf8),
                        completion: .contentProcessed { @Sendable _ in connection.cancel() })
                }
            }
        }
        let ready = AsyncStream<UInt16?> { continuation in
            server.listener.stateUpdateHandler = { @Sendable state in
                switch state {
                case .ready:
                    continuation.yield(server.listener.port?.rawValue)
                    continuation.finish()
                case .failed, .cancelled:
                    continuation.yield(nil)
                    continuation.finish()
                default: break
                }
            }
        }
        server.listener.start(queue: .global())
        for await port in ready {
            guard let port else { break }
            server.port = port
            return server
        }
        server.stop()
        throw SafariBrowser.Failure.failed("the test's server didn't start")
    }

    func stop() {
        listener.cancel()
        lock.withLock {
            held.forEach { $0.cancel() }
            held = []
        }
    }
}

/// What a page asked the network for, in its record (spec 014 FR-1446a, FR-1446b): a problem
/// report of 2026-12-21 (a shop's checkout that stopped working) held its requests, none with a
/// status, so nothing told a refused request from one the page never made.
@MainActor @Suite struct PageRequestTests {
    let base = URL(string: "https://test.example/")!

    private func waitFor(_ b: LockedBrowser, _ found: ([PageRecord.Event]) -> Bool) async -> [PageRecord.Event] {
        let deadline = ContinuousClock.now + .seconds(20)
        while !found(b.record.events), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return b.record.events
    }

    /// fixtures/issues/list-says-0-while-it-searches: `/records` answers after `after`, or never.
    private func library(after: Duration = .zero, silent: Bool = false) async throws -> PathServer {
        let page = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../../fixtures/issues/list-says-0-while-it-searches/page.html")
                .standardizedFileURL, encoding: .utf8)
        return try await PathServer.start { path in
            guard path.hasPrefix("/records") else { return PathServer.Answer(body: page) }
            let found = path.contains("nobody") ? "[]" : #"["Ann Example, 1901", "Ann Example, 1907"]"#
            return PathServer.Answer(type: "application/json", body: found, after: after, silent: silent)
        }
    }

    // Validates: FR-499
    @Test func aListIsReadAfterItsSearchIsOver() async throws {
        let site = try await library(after: .milliseconds(2500))
        defer { site.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        let found = try await b.open(site.base + "/search?name=ann")
        #expect(found.text.contains("Ann Example, 1907"), "\(found.text)")
        #expect(found.note == nil, "\(found)")
        let none = try await b.open(site.base + "/search?name=nobody")
        #expect(none.text.contains("Nothing found"), "\(none.text)")
    }

    // Validates: FR-499
    @Test func aListWhoseSearchGoesOnSaysSo() async throws {
        let site = try await library(silent: true)
        defer { site.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        let began = ContinuousClock.now
        let p = try await b.open(site.base + "/search?name=ann-secret-5")
        #expect(ContinuousClock.now - began < .seconds(15), "an answer that never comes isn't waited for")
        #expect(p.note?.contains("/records") == true && PageScripts.answer(p).contains(p.note ?? "?"), "\(p)")
        #expect(p.note?.contains("secret-5") == false, "the address's query is never shown: \(p)")
        // The note's seconds aren't a change on the page.
        let now = try await b.current()
        try await Task.sleep(for: .milliseconds(200))
        #expect(PageScripts.unchanged(now, try await b.current()), "\(now.text)")
    }

    /// Security review 2027-01-02: the page chooses the path, and a password in it is blanked only whole.
    @Test func anOpenRequestsPathStaysInsideLatchkeysSentence() {
        let r = PageRequests(PageRecord())
        r.wait(1, address: "https://shop.example/x):_done?key=secret-3", method: "GET", type: "fetch")
        let long = String(repeating: "a", count: 170) + "/hunter2-hunter2-hunter2"
        r.wait(2, address: "https://api.shop.example/\(long)", method: "GET", type: "fetch")
        r.wait(3, address: "https://ads.example/count", method: "GET", type: "fetch")
        let to = r.open(toSiteOf: "shop.example", within: .seconds(30)).map(\.to)
        #expect(to.count == 2, "only the page's own site: \(to)")
        #expect(
            !to.joined().contains(")") && !to.joined().contains("secret-3") && !to.joined().contains("hunter"), "\(to)")
    }

    // Validates: FR-1446a
    @Test func refusedHiddenAndUnansweredRequestsSaySo() async throws {
        let other = try await PathServer.start { _ in PathServer.Answer(status: 403, type: "application/json") }
        defer { other.stop() }
        let shop = try await PathServer.start { path in
            switch path.split(separator: "?").first {
            case "/limited": PathServer.Answer(status: 429, type: "text/html", body: "slow down")
            case "/fine": PathServer.Answer(type: "application/json", body: "{}")
            case "/never": PathServer.Answer(silent: true)
            default: PathServer.Answer(body: "<title>Cart</title><p>Cart</p>")
            }
        }
        defer { shop.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        _ = try await b.open(shop.base + "/cart")
        _ = try await b.run(
            """
            fetch('/limited?token=secret-77', {method: 'POST', body: 'body-secret-88'}); fetch('/fine');
            fetch('\(other.base)/hidden').catch(() => {}); fetch('/never?token=secret-99'); 1
            """)
        let events = await waitFor(b) { e in
            ["/limited", "/fine", "/hidden"].allSatisfy { p in e.contains { ($0.address ?? "").contains(p) } }
        }
        func one(_ path: String) -> PageRecord.Event? {
            events.first { $0.kind == "request" && ($0.address ?? "").contains(path) }
        }
        let limited = try #require(one("/limited"), "\(events)")
        #expect(limited.status == 429 && limited.method == "POST" && limited.type == "fetch", "\(limited)")
        #expect(limited.text == "text/html", "a page where data was asked for shows")
        #expect(limited.ms != nil)
        #expect(one("/fine")?.status == 200)
        // No permission to read it: WebKit tells the page, and Latchkey, no status, only that it failed.
        let hidden = try #require(one("/hidden"))
        #expect(hidden.status == nil && (hidden.text ?? "").contains("failed"), "\(hidden)")
        let page = await b.describe(name: "pshop", macLocked: true, displayAsleep: true, step: .seconds(30)).jsonText
        #expect(page.contains("/never") && page.contains("no answer yet"), "a request still waiting is told")
        for secret in ["secret-77", "body-secret-88", "secret-99"] {
            #expect(!page.contains(secret), "\(secret) is left out")
        }
        #expect(
            events.filter { ($0.address ?? "").contains("/fine") }.count == 1, "each request once: \(events)")
    }

    /// The page's own objects are never asked: reading a failed promise's reason runs none of the
    /// page's code.
    // Validates: FR-1446
    @Test func aFailedPromiseIsRecordedAndThePageCantTell() async throws {
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: "<p>Shop</p>", base: base)
        _ = try await b.run(
            """
            window.asked = 0;
            const e = new Error('x');
            for (const k of ['message', 'name', 'stack']) {
              Object.defineProperty(e, k, {get() { window.asked++; return 'got'; }});
            }
            e.toString = () => { window.asked++; return 'got'; };
            setTimeout(() => {
              Promise.reject(e); Promise.reject(new Error('fulfilment refused')); Promise.reject('plain words');
            }, 0); 1
            """)
        let events = await waitFor(b) { $0.filter { $0.type == "promise" }.count >= 3 }
        let texts = events.filter { $0.type == "promise" }.map { $0.text ?? "" }
        #expect(texts == ["a failed promise", "fulfilment refused", "plain words"], "\(events)")
        #expect(try await b.run("String(window.asked)") == "0")
    }

    // Validates: FR-1446, FR-1446a
    @Test func addressesInsideTextLoseTheirQueryValuesToo() {
        let r = PageRecord()
        r.add(
            PageRecord.Event(
                time: "", kind: "error", type: "promise",
                text: "GET https://shop.example/x?token=secret-55&b=1 failed (see /y?code=secret-66#secret-67)"))
        let text = r.events.first?.text ?? ""
        #expect(!text.contains("secret-"), "\(text)")
        #expect(text.contains("https://shop.example/x?") && text.hasSuffix("failed (see /y?…)"), "\(text)")
    }

    // Validates: FR-1446, FR-1446a
    @Test func textKeepsWhatIsUsefulAndNoValueOfAnAddress() {
        for (text, shown) in [
            ("https://shop.example?email=a@b.example&token=secret-1", "https://shop.example?…"),
            ("https://shop.example/p?q=(a)&token=secret-1", "https://shop.example/p?…"),
            ("/cb#access_token=secret-1", "/cb#…"),
            ("https://u:secret-1@shop.example/a", "https://shop.example/a"),
            ("f@https://x.example/app.js?v=secret-1:3:45", "f@https://x.example/app.js?…:3:45"),
            ("(https://x.example/app.js?v=1:3:45)", "(https://x.example/app.js?…:3:45)"),
            (
                "undefined is not an object (evaluating 'a?.b.c==d.e')",
                "undefined is not an object (evaluating 'a?.b.c==d.e')"
            ),
            ("/verify?confirm&token=secret-1", "/verify?…"),
            ("verify?confirm&token=secret-1", "verify?…"),
            ("shop/cb?new:x&token=secret-1", "shop/cb?…"),
            ("cb?user:id=secret-1", "cb?…"),
            ("/cb?token=secret-1&next=https://shop.example/a", "/cb?…"),
            ("https://a.example,https://u:secret-1@b.example/x", "https://a.example,https://b.example/x"),
            ("go?" + String(repeating: "n", count: 80) + "=secret-1", "go?…"),
            ("x ?? y == 2, #submit is missing", "x ?? y == 2, #submit is missing"),
            ("two  spaces\nand a line", "two  spaces\nand a line"),
        ] {
            #expect(PageRecord.shownText(text) == shown)
        }
    }

    // Validates: FR-1446b
    @Test func aFloodOfRequestsIsCountedNotKept() {
        let r = PageRecord()
        let kept = (0..<1000).filter { _ in r.requests.mayRecord(trouble: false) }.count
        #expect(kept >= 100 && kept <= 200, "\(kept)")
        #expect(r.dropped == 1000 - kept)
        #expect(r.requests.mayRecord(trouble: true), "a refused request still has its place")
    }

    // Validates: FR-1446a
    @Test func aLongAddressIsCutBeforeItIsKeptAndTheNewestWaitingStay() {
        let r = PageRecord()
        let long = "https://shop.example/a?q=" + String(repeating: "x", count: 5_000_000)
        for n in 0..<(PageRequests.waitingLimit + 20) {
            r.requests.wait(
                UInt64(n), address: n == 0 ? "https://shop.example/first" : long + "\(n)", method: "GET", type: "fetch")
        }
        let kept = r.requests.unanswered()
        #expect(kept.allSatisfy { ($0.address ?? "").count <= PageRecord.maxText })
        #expect(kept.count == PageRequests.waitingLimit)
        #expect(!kept.contains { $0.address == "https://shop.example/first" }, "the oldest makes room")
    }

    /// WebKit's numbers for the kinds of request, which have no public names.
    // Validates: FR-1446a
    @Test func eachKindOfRequestHasItsName() async throws {
        let server = try await PathServer.start { path in
            switch path {
            case "/":
                PathServer.Answer(
                    body: "<link rel=stylesheet href=/a.css><script src=/a.js></script><img src=/a.png><p>t</p>")
            case "/fine.png": PathServer.Answer(type: "image/png", body: "x")
            default: PathServer.Answer(status: 404, type: "text/plain", body: "no")
            }
        }
        defer { server.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        _ = try await b.open(server.base + "/")
        _ = try await b.run(
            "const x = new XMLHttpRequest(); x.open('GET', '/x'); x.send(); fetch('/f'); new Image().src = '/fine.png'; 1"
        )
        let kinds = [
            "/a.css": "stylesheet", "/a.js": "script", "/a.png": "image", "/x": "xmlhttprequest", "/f": "fetch",
        ]
        let events = await waitFor(b) { e in
            kinds.keys.allSatisfy { p in e.contains { $0.kind == "request" && $0.address == server.base + p } }
        }
        for (path, kind) in kinds {
            let e = events.first { $0.kind == "request" && $0.address == server.base + path }
            #expect(e?.type == kind && e?.status == 404, "\(path): \(String(describing: e))")
        }
        #expect(!events.contains { ($0.address ?? "").hasSuffix("fine.png") }, "a picture that came is left out")
    }

    /// A busy page's ordinary requests don't push out what went wrong before them, and pictures
    /// that came fine take no room.
    // Validates: FR-1446b
    @Test func whatWentWrongOutlivesOrdinaryRequests() {
        let r = PageRecord()
        r.add(PageRecord.Event(time: "t", kind: "request", address: "https://a.example/checkout", status: 403))
        r.add(PageRecord.Event(time: "t", kind: "blocked", address: "https://a.example/x.js"))
        for i in 0..<(PageRecord.limit + 20) {
            r.add(PageRecord.Event(time: "t", kind: "request", status: 200, text: "\(i)"))
        }
        #expect(r.events.count == PageRecord.limit + 2)
        #expect(r.events.first?.status == 403 && r.events[1].kind == "blocked")
        #expect(r.dropped == 20)
        for i in 0..<(PageRecord.troubleLimit + 5) {
            r.add(PageRecord.Event(time: "t", kind: "error", text: "\(i)"))
        }
        #expect(r.events.count == PageRecord.limit + PageRecord.troubleLimit, "errors are bounded too")
        #expect(r.events.last?.text == "\(PageRecord.troubleLimit + 4)")
    }
}

/// The same in a Safari tab of Claude's.
@Suite struct ReplacedSafariTabTests {
    // Validates: FR-445b
    @Test func aLoadReplacedInClaudesSafariTabIsNeverAnsweredWithTheOtherPage() async throws {
        let b = SafariBrowser(scripts: FakeSafariTabs(), settleLimit: .seconds(2))
        _ = try await b.openTab("https://shop.example/")
        let calls = (1...4).map { n in
            (
                n,
                Task { () -> String in
                    do { return try await b.load("https://shop.example/order\(n)").url } catch SafariBrowser.Failure
                        .replaced
                    {
                        return "replaced"
                    }
                }
            )
        }
        var own = 0
        for (n, call) in calls {
            let url = try await call.value
            #expect(url == "replaced" || url == "https://shop.example/order\(n)", "order \(n) answered with \(url)")
            if url != "replaced" { own += 1 }
        }
        #expect(own == 1)
    }

    // Validates: FR-445b
    @Test func aCallInASafariTabNeverAnswersWithThePageAnotherCallLoaded() async throws {
        let safari = FakeSafariTabs()
        let b = SafariBrowser(scripts: safari, settleLimit: .seconds(2))
        _ = try await b.openTab("https://shop.example/")
        let calls: [(String, @Sendable () async throws -> String)] = [
            ("read", { try await b.read(offset: 0).url }),
            ("click", { try await b.click("e1").url }),
            ("type", { try await b.type("e1", text: "one", submit: true).url }),
            ("scroll", { try await b.scroll(nil, direction: "down", amount: nil).page.url }),
        ]
        for (name, call) in calls {
            _ = try await b.load("https://shop.example/\(name)")
            let before = safari.calls.count
            async let asked: String = {
                do { return try await call() } catch SafariBrowser.Failure.replaced { return "replaced" }
            }()
            // The other call comes once this one is under way.
            let deadline = ContinuousClock.now + .seconds(5)
            while safari.calls.count == before, ContinuousClock.now < deadline { await Task.yield() }
            let other = try await b.load("https://shop.example/other")
            #expect(other.url == "https://shop.example/other")
            let url = try await asked
            #expect(url == "replaced" || url == "https://shop.example/\(name)", "\(name) answered with \(url)")
        }
    }

    // Validates: FR-445b
    @Test func aScriptInASafariTabNeverAnswersFromThePageAnotherCallLoaded() async throws {
        let safari = FakeSafariTabs()
        let b = SafariBrowser(scripts: safari, settleLimit: .seconds(2))
        _ = try await b.openTab("https://shop.example/")
        let script = Task { try await b.run("1 + 1") }
        let deadline = ContinuousClock.now + .seconds(5)
        while !safari.calls.contains(where: { $0.args.contains { $0.contains("return 'started'") } }),
            ContinuousClock.now < deadline
        { await Task.yield() }
        _ = try await b.load("https://shop.example/other")
        switch await script.result {
        case .success(let said): Issue.record("answered \(said)")
        case .failure(SafariBrowser.Failure.replaced(let acted)): #expect(acted)
        case .failure(let e): Issue.record("\(e)")
        }
    }

    // Validates: FR-445b
    @Test func anAddressThatIsRefusedReplacesNothing() async throws {
        let b = SafariBrowser(scripts: FakeSafariTabs(), settleLimit: .seconds(2))
        _ = try await b.openTab("https://shop.example/")
        async let first = b.load("https://shop.example/one").url
        await Task.yield()
        await #expect(throws: SafariBrowser.Failure.self) { try await b.load("javascript:alert(1)") }
        #expect(try await first == "https://shop.example/one")
    }
}

/// Two calls that open addresses in one page (spec 005 FR-445b; several
/// addresses asked for at once in one page, and every answer showed the same one).
@MainActor @Suite struct ReplacedPageTests {
    private func shop() async throws -> PathServer {
        try await PathServer.start { path in
            switch path {
            case "/slow": PathServer.Answer(body: "<title>Slow</title><p>order slow</p>", after: .seconds(3))
            // Keeps changing, so the reading waits for it to be still while another load starts.
            case "/busy":
                PathServer.Answer(
                    body:
                        "<title>Busy</title><p id=p>order busy</p><script>setInterval(() => { p.append(' .') }, 50)</script>"
                )
            default: PathServer.Answer(body: "<title>\(path)</title><p>order \(path)</p>", after: .milliseconds(700))
            }
        }
    }

    private func isReplaced(_ error: any Error) -> Bool {
        if case SafariBrowser.Failure.replaced = error { return true }
        return false
    }

    // Validates: FR-445b
    @Test func aLoadReplacedByAnotherCallIsNeverAnsweredWithTheOtherPage() async throws {
        let server = try await shop()
        defer { server.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        let first = Task { try await b.open(server.base + "/slow") }
        try await Task.sleep(for: .milliseconds(500))
        let second = Task { try await b.open(server.base + "/two") }
        switch await first.result {
        case .success(let p): Issue.record("answered with \(p.url)")
        case .failure(let e): #expect(isReplaced(e), "\(e)")
        }
        let p = try await second.value
        #expect(p.url == server.base + "/two" && p.text.contains("order /two"), "\(p)")
    }

    // Validates: FR-445b
    @Test func aPageReplacedWhileItIsReadIsNeverAnsweredWithTheOtherPage() async throws {
        let server = try await shop()
        defer { server.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        let first = Task { try await b.open(server.base + "/busy") }
        let deadline = ContinuousClock.now + .seconds(20)
        while !b.record.events.contains(where: { $0.kind == "finish" }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let second = try await b.open(server.base + "/two")
        #expect(second.url == server.base + "/two")
        switch await first.result {
        case .success(let p): Issue.record("answered with \(p.url)")
        case .failure(let e): #expect(isReplaced(e), "\(e)")
        }
    }

    /// The report's case: every answer is of its own address or says it was replaced.
    // Validates: FR-445b
    @Test func manyLoadsAtOnceEachAnswerForThemselves() async throws {
        let server = try await shop()
        defer { server.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        let calls = (1...6).map { n in
            (
                n,
                Task { () -> String in
                    do { return try await b.open(server.base + "/order\(n)").url } catch SafariBrowser.Failure.replaced
                    {
                        return "replaced"
                    }
                }
            )
        }
        var own = 0
        for (n, call) in calls {
            let url = try await call.value
            #expect(url == "replaced" || url == server.base + "/order\(n)", "order \(n) answered with \(url)")
            if url != "replaced" { own += 1 }
        }
        #expect(own == 1, "one page holds one address")
    }

    /// A page with a field and a button that keeps what reached it.
    nonisolated private static let desk = """
        <title>Desk</title><p>desk</p><input id=f><button id=b>Pay</button>
        <script>window.got = 0; document.addEventListener('mousedown', () => got++, true);</script>
        """

    private func desks() async throws -> PathServer {
        try await PathServer.start { _ in PathServer.Answer(body: Self.desk) }
    }

    private func reference(_ p: PageScripts.Page, _ kind: String) throws -> String {
        try #require(p.elements.first { $0.kind.contains(kind) }).ref
    }

    /// What reached the page the other call loaded: nothing of this call's.
    private func untouched(_ b: LockedBrowser) async throws {
        #expect(try await b.run("got + '|' + document.getElementById('f').value") == "0|")
    }

    // Validates: FR-445b
    @Test func aClickNeverLandsOnThePageAnotherCallLoaded() async throws {
        let server = try await desks()
        defer { server.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        let button = try reference(try await b.open(server.base + "/one"), "button")
        let click = Task { try await b.click(button) }
        await Task.yield()
        let other = try await b.open(server.base + "/two")
        switch await click.result {
        case .success(let p): Issue.record("answered with \(p.url)")
        case .failure(let e): #expect(isReplaced(e), "\(e)")
        }
        #expect(other.url == server.base + "/two")
        try await untouched(b)
    }

    // Validates: FR-445b
    @Test func aDownloadCutOffByAnotherCallsPageSaysSo() async throws {
        let server = try await shop()
        defer { server.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        _ = try await b.open(server.base + "/one")
        let saving = Task { try await b.fetchFile(ref: nil, url: server.base + "/slow", maxBytes: 1000) }
        try await Task.sleep(for: .milliseconds(300))
        _ = try await b.open(server.base + "/two")
        switch await saving.result {
        case .success(let f): Issue.record("answered with \(f.address), \(f.fetched.state)")
        case .failure(let e): #expect(isReplaced(e), "\(e)")
        }
    }

    // Validates: FR-445b
    @Test func typingStopsWhenAnotherCallLoadsItsPage() async throws {
        let server = try await desks()
        defer { server.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        let field = try #require(try await b.open(server.base + "/one").elements.first { $0.kind != "button" }).ref
        let typing = Task { try await b.type(field, text: String(repeating: "abcdefgh ", count: 30), submit: true) }
        let deadline = ContinuousClock.now + .seconds(10)
        while try await b.run("document.getElementById('f').value.length") == "0", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = try await b.open(server.base + "/two")
        // Where typing gone on would go.
        _ = try await b.run("document.getElementById('f').focus(); 1")
        switch await typing.result {
        case .success(let p): Issue.record("answered with \(p.url)")
        case .failure(SafariBrowser.Failure.replaced(let acted)): #expect(acted, "some of it was typed")
        case .failure(let e): Issue.record("\(e)")
        }
        try await untouched(b)
    }
}
