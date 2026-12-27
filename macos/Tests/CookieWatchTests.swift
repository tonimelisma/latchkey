import Foundation
import Testing
import WebKit

@testable import Latchkey

/// Spec 005 FR-453, FR-454: Latchkey's log says which sign-in cookies Claude's pages took from
/// Safari, how old Safari's cookie file was, and when a site changed one of them, by name and
/// never by value (a shop can sign Safari out after Claude's page used a copy).
@MainActor @Suite struct CookieWatchTests {
    static func cookie(
        _ name: String, _ value: String, domain: String = ".shop.example", httpOnly: Bool = false
    ) -> HTTPCookie {
        var p: [HTTPCookiePropertyKey: Any] = [
            .domain: domain, .name: name, .path: "/", .value: value, .expires: Date().addingTimeInterval(3600),
        ]
        if httpOnly { p[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        return HTTPCookie(properties: p)!
    }

    /// Only a server can set an HttpOnly cookie, and sign-ins keep their tokens in those or in
    /// cookies named for a token; page scripts' own cookies (analytics) are neither.
    // Validates: FR-453
    @Test func signInCookiesAreHttpOnlyOrNamedForAToken() {
        #expect(CookieWatch.isSignIn(name: "refreshToken", httpOnly: true))
        #expect(CookieWatch.isSignIn(name: "SESSION", httpOnly: true))
        #expect(CookieWatch.isSignIn(name: "idToken", httpOnly: false))
        #expect(CookieWatch.isSignIn(name: "access_token", httpOnly: false))
        #expect(!CookieWatch.isSignIn(name: "kampyleUserSession", httpOnly: false))
        #expect(!CookieWatch.isSignIn(name: "_px3", httpOnly: false))
    }

    // Validates: FR-421, FR-453
    @Test func theCopyLineNamesTheSignInCookiesAndTheFilesAgeNeverAValue() throws {
        let set = [
            Self.cookie("refreshToken", "SECRET-R", httpOnly: true), Self.cookie("idToken", "SECRET-I"),
            Self.cookie("_px3", "SECRET-P"),
        ]
        let line = try #require(CookieWatch.copyLine(site: "www.shop.example", set: set, fileAge: 272))
        #expect(line.contains("www.shop.example"))
        #expect(line.contains("3 of Safari's cookies"))
        #expect(line.contains("idToken") && line.contains("refreshToken") && !line.contains("_px3"))
        #expect(line.contains("4 min"), "Safari's cookie file was written 272 s before: \(line)")
        #expect(!line.contains("SECRET"))
        #expect(CookieWatch.copyLine(site: "www.shop.example", set: [], fileAge: 5) == nil, "nothing set: no line")
        let unknown = try #require(CookieWatch.copyLine(site: "a.example", set: set, fileAge: nil))
        #expect(unknown.contains("age unknown"))
    }

    /// A site replacing, removing, or adding a sign-in cookie is one line per site; a cookie it
    /// leaves alone and a page script's own cookie are not told.
    // Validates: FR-454
    @Test func changesAreToldPerSiteByNameOnly() {
        var watch = CookieWatch.Seen()
        watch.note(
            [
                Self.cookie("refreshToken", "R1", httpOnly: true), Self.cookie("idToken", "I1"),
                Self.cookie("_px3", "P1"),
            ],
            fromSafari: true)
        let after = [
            Self.cookie("refreshToken", "R2", httpOnly: true),  // replaced
            Self.cookie("_px3", "P2"),  // not a sign-in cookie
            Self.cookie("accessToken", "A1", httpOnly: true),  // new
            Self.cookie("sid", "S1", domain: "other.example", httpOnly: true),  // another site, new
        ]
        let lines = watch.changes(now: after).sorted()
        #expect(lines.count == 2, "\(lines)")
        #expect(lines[0].hasPrefix("other.example"))
        #expect(lines[0].contains("new: sid"))
        #expect(lines[1].hasPrefix("shop.example"))
        #expect(lines[1].contains("replaced Safari's refreshToken"))
        #expect(lines[1].contains("removed Safari's idToken"))
        #expect(lines[1].contains("new: accessToken"))
        #expect(!lines.joined().contains("R2") && !lines.joined().contains("A1"))
        #expect(watch.changes(now: after).isEmpty, "nothing changed since")
        // A second renewal of what the site set is told again, no longer as Safari's.
        let again = watch.changes(now: [Self.cookie("refreshToken", "R3", httpOnly: true)] + after.dropFirst())
        #expect(again.count == 1 && again[0].contains("replaced refreshToken") && !again[0].contains("Safari's"))
    }

    /// 2026-11-29: one site changed its sign-in cookies about 30 times in a minute, and its lines
    /// crowded every other line out of a report's log and of latchkey_log. Repeats of one site
    /// are one line: how many, the first and last time, every name.
    // Validates: FR-454
    @Test func aBurstOfChangesIsOneLine() throws {
        var b = CookieWatch.Bursts()
        let start = Date(timeIntervalSince1970: 1_800_000_000)  // 2027-01-15 08:00:00 UTC
        for i in 0..<30 {
            var t = CookieWatch.Seen.Told()
            t.replaced = [i == 29 ? "_px3token" : "sessionToken"]
            b.add(["shop.example": t], at: start.addingTimeInterval(Double(i) * 2))
            #expect(b.due(now: start.addingTimeInterval(Double(i) * 2 + 1)).isEmpty, "still changing")
        }
        var other = CookieWatch.Seen.Told()
        other.new = ["sid"]
        b.add(["other.example": other], at: start.addingTimeInterval(58))
        let lines = b.due(now: start.addingTimeInterval(58 + CookieWatch.Bursts.quiet))
        #expect(lines.count == 2, "one line per site: \(lines)")
        let shop = try #require(lines.first { $0.hasPrefix("shop.example") })
        #expect(shop.contains("30 times") && shop.contains("08:00:00") && shop.contains("08:00:58 UTC"), "\(shop)")
        #expect(shop.contains("replaced _px3token, sessionToken"), "\(shop)")
        let single = try #require(lines.first { $0.hasPrefix("other.example") })
        #expect(
            single == "other.example changed sign-in cookies in your AI's pages: new: sid", "one change reads as before"
        )
        #expect(b.due(now: start.addingTimeInterval(1000)).isEmpty && b.next() == nil, "nothing left")
    }

    /// A site that never stops changing is still told, once per `longest`.
    // Validates: FR-454
    @Test func aSiteThatNeverStopsIsToldOncePerMinute() {
        var b = CookieWatch.Bursts()
        let start = Date()
        var t = CookieWatch.Seen.Told()
        t.replaced = ["sessionToken"]
        var told: [String] = []
        for i in 0..<130 {
            let at = start.addingTimeInterval(Double(i))
            b.add(["shop.example": t], at: at)
            told += b.due(now: at)
        }
        #expect(told.count == 2, "\(told)")
        #expect(b.write().count == 1, "the rest when asked")
    }

    /// A real page renewing its token over and over: one line, written when Latchkey is asked for
    /// its log (a report, latchkey_log) without waiting for the site to go quiet.
    // Validates: FR-454
    @Test func aPageChurningItsTokenLogsOneLine() async throws {
        let told = Told()
        let pages = OwnPages(cookies: { [] }, isLocked: { false }, record: { told.add($0) })
        defer { pages.closeAll() }
        let name = try await pages.open(html: "<p>Hi</p>", base: URL(string: "https://test.example/")!)
        // Each renewal its own write, further apart than the watch's look (300 ms), so the watch sees
        // several changes: timers in an off-screen page may be held and fire together (on a
        // busy Mac one look can see all of them).
        for i in 0..<4 {
            _ = try await pages.page(name).run("document.cookie = 'accessToken=v\(i); path=/'; 1")
            try await Task.sleep(for: .milliseconds(700))
        }
        try await Task.sleep(for: .seconds(1))
        pages.writeLog()
        let lines = told.lines.filter { $0.contains("test.example changed sign-in cookies") }
        #expect(lines.count == 1, "\(told.lines)")
        #expect(lines.first?.contains("times") == true, "\(lines)")
        #expect(!told.lines.joined().contains("=v"), "never a value")
    }

    /// In a real WebKit page: Safari's token is copied (told), then the page replaces it (told).
    // Validates: FR-454
    @Test func aPageReplacingSafarisTokenIsLogged() async throws {
        let jar = LockedBrowserTests.Jar()
        jar.cookies = [
            SafariCookies.Cookie(
                domain: "test.example", name: "accessToken", path: "/", value: "from-safari", secure: false,
                httpOnly: false, expires: Date().addingTimeInterval(3600))
        ]
        let told = Told()
        let pages = OwnPages(cookies: { jar.cookies }, isLocked: { true }, fileAge: { 30 }, record: { told.add($0) })
        defer { pages.closeAll() }
        let name = try await pages.open(html: "<p>Hi</p>", base: URL(string: "https://test.example/")!)
        #expect(
            told.lines.contains { $0.contains("test.example") && $0.contains("accessToken") && $0.contains("30 s") })
        _ = try await pages.page(name).run("document.cookie = 'accessToken=from-site; path=/'; 1")
        let deadline = ContinuousClock.now + .seconds(5)
        while !told.lines.contains(where: { $0.contains("replaced Safari's accessToken") }),
            ContinuousClock.now < deadline
        {
            try await Task.sleep(for: .milliseconds(50))
            pages.writeLog()  // without waiting for the site to go quiet
        }
        let jarNow = (try? await pages.page(name).run("document.cookie.replace(/=[^;]*/g, '=…')")) ?? "?"
        #expect(
            told.lines.contains { $0.contains("replaced Safari's accessToken") },
            "\(told.lines); the page's cookies (names): \(jarNow)")
        #expect(!told.lines.joined().contains("from-"))
    }

    /// A store read by hand, to say when it answers and what.
    @MainActor final class Reader {
        var reads = 0
        var atOnce = 0
        var mostAtOnce = 0
        var takes: Duration = .zero
        var copied: Set<String> = []
        var holds: [HTTPCookie] = []

        func read() async -> [HTTPCookie]? {
            reads += 1
            atOnce += 1
            mostAtOnce = max(mostAtOnce, atOnce)
            let now = holds
            try? await Task.sleep(for: takes)
            atOnce -= 1
            return now
        }
    }

    /// 2026-12-26: looks took longer than the pause before the next, so they came without end.
    // Validates: FR-1356
    @Test func looksComeOneAtATimeAndTheLastChangeIsSeen() async throws {
        let reader = Reader()
        reader.takes = .milliseconds(700)
        var seen: [[String]] = []
        let watch = CookieWatch(
            store: WKWebsiteDataStore.nonPersistent().httpCookieStore, record: { _ in },
            read: { _ in await reader.read() }, copiedDomains: { _ in [] },
            changed: { all, _ in seen.append(all.map(\.value)) })
        defer { watch.stop() }
        for i in 0..<20 {
            reader.holds = [Self.cookie("sid", "v\(i)")]
            watch.check()
            try await Task.sleep(for: .milliseconds(100))
        }
        for _ in 0..<100 where seen.last != ["v19"] { try await Task.sleep(for: .milliseconds(50)) }
        #expect(seen.last == ["v19"], "\(seen)")
        #expect(reader.mostAtOnce == 1 && reader.reads <= 5, "\(reader.reads) looks, \(reader.mostAtOnce) at once")
    }

    /// A store that doesn't answer once is asked again; one that never does, not for ever.
    // Validates: FR-1356
    @Test func aLookWithoutAnAnswerIsMadeAgain() async throws {
        var reads = 0
        var seen = 0
        func watch(answersAt: Int) -> CookieWatch {
            CookieWatch(
                store: WKWebsiteDataStore.nonPersistent().httpCookieStore, record: { _ in },
                read: { _ in
                    reads += 1
                    return reads >= answersAt ? [] : nil
                }, copiedDomains: { _ in [] }, changed: { _, _ in seen += 1 })
        }
        let second = watch(answersAt: 2)
        second.check()
        for _ in 0..<100 where seen == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(seen == 1 && reads == 2)
        second.stop()
        reads = 0
        let never = watch(answersAt: .max)
        never.check()
        for _ in 0..<100 where reads < CookieWatch.tries { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(500))
        #expect(reads == CookieWatch.tries && seen == 1)
        never.stop()
    }

    /// The pages closing or the unlock forgets which domains Safari's cookies were copied for; an
    /// answer asked for before that still holds the copies.
    // Validates: FR-1353
    @Test func anAnswerNamesTheCopiesForgottenWhileItWasRead() async throws {
        let reader = Reader()
        reader.copied = ["a.test"]
        reader.holds = [Self.cookie("sid", "from-safari", domain: "a.test")]
        let store = WKWebsiteDataStore.nonPersistent().httpCookieStore
        let answer = await CookieWatch.snapshot(
            of: store,
            read: { _ in
                let all = await reader.read()
                reader.copied = ["b.test"]
                return all
            }, copiedDomains: { _ in reader.copied })
        #expect(answer?.copied == ["a.test", "b.test"])
    }

    /// The store of pages that are closed is never taken for what the next pages hold.
    // Validates: FR-1353
    @Test func anAnswerAfterThePagesClosedIsDropped() async throws {
        let reader = Reader()
        reader.takes = .milliseconds(300)
        var told = 0
        let watch = CookieWatch(
            store: WKWebsiteDataStore.nonPersistent().httpCookieStore, record: { _ in },
            read: { _ in await reader.read() }, copiedDomains: { _ in [] }, changed: { _, _ in told += 1 })
        let look = Task { await watch.lookNow() }
        for _ in 0..<100 where reader.reads == 0 { try await Task.sleep(for: .milliseconds(10)) }
        watch.stop()
        await look.value
        #expect(reader.reads == 1 && told == 0)
    }

    final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [String] = []
        var lines: [String] { lock.withLock { held } }
        func add(_ s: String) { lock.withLock { held.append(s) } }
    }
}
