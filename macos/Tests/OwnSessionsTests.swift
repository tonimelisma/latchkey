import Foundation
import Testing
import WebKit

@testable import Latchkey

/// Spec 013 FR-1350 to FR-1355: Latchkey signs in itself where it holds a password, so Safari
/// stays signed in; it keeps those sign-ins; a site where that can't finish falls back to Safari's.
@MainActor @Suite struct OwnSessionsTests {
    static let imported = Date(timeIntervalSince1970: 1_800_000_000)
    static let a = SavedSignIn(title: "A", site: "a.test", user: "ann", password: "pw-a", otp: nil)
    static let g = SavedSignIn(title: "G", site: "accounts.g.test", user: "gil", password: "pw-g", otp: nil)

    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        /// The real time, for pages whose cookies WebKit dates by it.
        static func live() -> Clock {
            let c = Clock()
            c.now = Date()
            return c
        }
    }

    static func sessions(
        _ logins: [SavedSignIn] = [a, g], vault: MemoryVault = MemoryVault(), clock: Clock = Clock(), on: Bool = true,
        saveEvery: TimeInterval = 3600, record: @escaping @Sendable (String) -> Void = { _ in }
    ) throws -> (OwnSessions, SignInStore, MemoryVault) {
        let store = SignInStore(vault: MemoryVault())
        try store.replace(with: logins, at: imported)
        let s = OwnSessions(
            signIns: store, vault: vault, now: { clock.now }, saveEvery: saveEvery, record: record)
        s.on = { on }
        return (s, store, vault)
    }

    static func cookie(
        _ domain: String, _ name: String = "sid", _ value: String = "v1", expires: Date? = nil, httpOnly: Bool = true,
        secure: Bool = true
    ) -> HTTPCookie {
        var p: [HTTPCookiePropertyKey: Any] = [.domain: domain, .path: "/", .name: name, .value: value]
        if secure { p[.secure] = "TRUE" }
        if let expires { p[.expires] = expires }
        if httpOnly { p[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        return HTTPCookie(properties: p)!
    }

    // Validates: FR-1350
    @Test func theSitesWithAPasswordAreLatchkeysOwn() throws {
        let (s, _, _) = try Self.sessions()
        #expect(s.isOwn("a.test") && s.isOwn("www.a.test") && s.isOwn("accounts.g.test"))
        #expect(!s.isOwn("b.test") && !s.isOwn("evil-a.test"))
        // Any page of the same registered site, as Passwords fills (2026-11-21).
        #expect(s.isOwn("g.test") && s.isOwn("login.g.test"))
        #expect(s.ownSite("www.a.test") == "a.test")
        // A cookie reaches an own site from the site, under it, or a wider domain of it.
        #expect(s.reaches(".a.test") && s.reaches("x.a.test") && s.reaches(".g.test") && s.reaches("accounts.g.test"))
        #expect(!s.reaches("b.test") && !s.reaches("evil-a.test") && s.reaches("other.g.test"))
    }

    // Validates: FR-1354
    @Test func whileSignInIsOffNothingIsOwn() async throws {
        let (s, _, _) = try Self.sessions(on: false)
        #expect(!s.isOwn("a.test") && !s.reaches(".a.test"))
        await s.keep([Self.cookie("a.test")])
        #expect(await s.kept().isEmpty)
    }

    // Validates: FR-1353
    @Test func keepsOnlyCookiesThatReachAnOwnSite() async throws {
        let (s, _, vault) = try Self.sessions()
        let later = Self.imported.addingTimeInterval(30 * 86400)
        await s.keep([Self.cookie("a.test", expires: later), Self.cookie(".g.test", "SID"), Self.cookie("b.test")])
        let kept = await s.kept().map { "\($0.domain) \($0.name)" }.sorted()
        #expect(kept == [".g.test SID", "a.test sid"])
        #expect(vault.items[OwnSessions.account] != nil)
        // Nothing changed: nothing written.
        let writes = vault.changes.count
        await s.keep([Self.cookie("a.test", expires: later), Self.cookie(".g.test", "SID"), Self.cookie("b.test")])
        #expect(vault.changes.count == writes)
        // A cookie the site took away goes.
        await s.keep([Self.cookie(".g.test", "SID")])
        #expect(await s.kept().map(\.name) == ["SID"])
    }

    // Validates: FR-1353
    @Test func expiredAndOldSessionCookiesGo() async throws {
        let clock = Clock()
        let (s, _, _) = try Self.sessions(clock: clock)
        await s.keep([
            Self.cookie("a.test", "short", expires: Self.imported.addingTimeInterval(3600)),
            Self.cookie("a.test", "session"),
        ])
        #expect(await s.kept().count == 2)
        clock.now = Self.imported.addingTimeInterval(2 * 3600)
        #expect(await s.kept().map(\.name) == ["session"])
        // Unchanged, the session cookie keeps the day it was first kept: 14 days at most.
        await s.keep([Self.cookie("a.test", "session")])
        clock.now = Self.imported.addingTimeInterval(15 * 86400)
        #expect(await s.kept().isEmpty)
    }

    // Validates: FR-1353
    @Test func aKeptCookieComesBackWhole() async throws {
        let (s, _, vault) = try Self.sessions()
        let later = Self.imported.addingTimeInterval(86400)
        await s.keep([Self.cookie("a.test", "sid", "secret-v", expires: later)])
        // Another copy of the app reads what this one kept (a restart).
        let store = SignInStore(vault: MemoryVault())
        try store.replace(with: [Self.a], at: Self.imported)
        let again = OwnSessions(signIns: store, vault: vault, now: { Self.imported })
        again.on = { true }
        let c = try #require(await again.kept().first)
        #expect(c.name == "sid" && c.value == "secret-v" && c.domain == "a.test" && c.isSecure && c.isHTTPOnly)
        #expect(c.expiresDate == later)
    }

    /// Security review 2026-11-30 (FR-421b, ADR 0228): a cookie without Secure may have come in a
    /// plain-HTTP answer, an attacker's, so it is never kept as the Owner's sign-in.
    // Validates: FR-421b
    @Test func aCookieWithoutSecureIsNotKept() async throws {
        let (s, _, _) = try Self.sessions()
        let later = Self.imported.addingTimeInterval(86400)
        await s.keep([
            Self.cookie("a.test", "planted", "x", expires: later, secure: false),
            Self.cookie("a.test", "sid", "v", expires: later),
        ])
        #expect(await s.kept().map(\.name) == ["sid"])
        // One kept on disk before (by an earlier version) isn't set in a new store either.
        let (t, _, vault) = try Self.sessions()
        let old = OwnSessions.Contents(cookies: [
            .init(Self.cookie("a.test", "planted", "x", expires: later, secure: false), kept: Self.imported)
        ])
        vault.items[OwnSessions.account] = try JSONEncoder().encode(old)
        #expect(await t.kept().isEmpty)
    }

    /// decided 2026-11-22 ("Decide fresh each time"): a site that fell back under the old sign-in
    /// (kept in the item as fellBack) is Latchkey's own again; the rest of the item still reads.
    // Validates: FR-1350
    @Test func anOldFallbackIsForgottenAndTheItemStillReads() async throws {
        let vault = MemoryVault()
        vault.items[OwnSessions.account] = Data(
            #"{"cookies":[],"fellBack":["a.test"],"fellBackFor":0,"fellBackRules":8}"#.utf8)
        let (s, _, _) = try Self.sessions([Self.a], vault: vault)
        #expect(s.isOwn("a.test"))
        await s.keep([Self.cookie("a.test")])
        #expect(await s.kept().count == 1)
    }

    /// 2026-12-26: the settings window couldn't scroll. Each change of any cookie matched every cookie
    /// with every saved site on the main thread, working out each site's registered name again.
    // Validates: FR-1356
    @Test func matchingManyCookiesWithManySitesIsALookup() throws {
        let logins = (0..<300).map {
            SavedSignIn(title: "S", site: "login.site\($0).test", user: "ann", password: "pw", otp: nil)
        }
        let (s, _, _) = try Self.sessions(logins)
        #expect(s.reaches("site7.test"))
        let spent = ContinuousClock().measure {
            for i in 0..<500 { #expect(!s.reaches("ads.tracker\(i).test")) }
        }
        #expect(spent < .milliseconds(500), "500 cookies with 300 saved sites took \(spent)")
    }

    /// Not one Keychain write for each cookie a site renews.
    // Validates: FR-1356
    @Test func aSiteRenewingItsCookieOverAndOverIsWrittenOnce() async throws {
        let (s, _, vault) = try Self.sessions()
        for i in 0..<20 { await s.keep([Self.cookie("a.test", "sid", "v\(i)")]) }
        #expect(vault.changes.count == 1, "\(vault.changes.count) writes")
        #expect(await s.kept().map(\.value) == ["v19"], "the newest is what a new store gets")
    }

    // Validates: FR-1356
    @Test func theKeychainIsNeverWrittenOnTheMainThread() async throws {
        let vault = MemoryVault()
        let (s, _, _) = try Self.sessions(vault: vault)
        await s.keep([Self.cookie("a.test")])
        #expect(vault.changes.count == 1 && vault.mainThreadWrites == 0)
    }

    /// The lookup answers as comparing with each site did, for every kind of name.
    // Validates: FR-1350, FR-1356
    @Test func theLookupAnswersAsComparingEachSiteDid() {
        let sites = [
            "a.test", "accounts.google.com", "shop.example.co.uk", "127.0.0.1", "app.herokuapp.com", "github.io",
            "xn--bcher-kva.example",
        ]
        let domains =
            sites + sites.map { "." + $0 } + sites.map { "www." + $0 } + [
                ".google.com", "mail.google.com", "com", "co.uk", ".example.co.uk", "other.example.co.uk",
                "example.co.uk",
                "herokuapp.com", "other.herokuapp.com", "me.github.io", "0.0.1", "10.0.0.1", "evil-a.test", "test",
                "example", "bcher.example", "A.TEST", "a.test.", "", ".", "b.test", "nota.test.evil.com",
            ]
        func compared(_ domain: String) -> Bool {
            let d = OwnSessions.bare(domain)
            guard !d.isEmpty else { return false }
            let mine = SiteMatch.registered(d)
            return sites.contains {
                $0 == d || $0.hasSuffix("." + d) || d.hasSuffix("." + $0)
                    || (mine != nil && SiteMatch.registered($0) == mine)
            }
        }
        let own = OwnSites(sites)
        for d in domains { #expect(own.reaches(d) == compared(d), "\(d)") }
        #expect(!OwnSites.none.reaches("a.test"))
    }

    // Validates: FR-1356
    @Test func whatWaitsIsWrittenWhenLatchkeyQuitsAndAfterAWhile() async throws {
        let (s, _, vault) = try Self.sessions()
        await s.keep([Self.cookie("a.test", "sid", "v1")])
        await s.keep([Self.cookie("a.test", "sid", "v2")])
        #expect(vault.changes.count == 1)
        await s.flush()
        #expect(vault.changes.count == 2 && Self.stored(vault) == ["v2"])
        await s.flush()
        #expect(vault.changes.count == 2, "nothing new: nothing written")
        // By itself, once `saveEvery` has passed.
        let (t, _, soon) = try Self.sessions(saveEvery: 0.2)
        await t.keep([Self.cookie("a.test", "sid", "v1")])
        await t.keep([Self.cookie("a.test", "sid", "v2")])
        for _ in 0..<100 where Self.stored(soon) != ["v2"] { try await Task.sleep(for: .milliseconds(50)) }
        #expect(Self.stored(soon) == ["v2"])
    }

    static func stored(_ vault: MemoryVault) -> [String] {
        guard let data = vault.read(OwnSessions.account),
            let c = try? JSONDecoder().decode(OwnSessions.Contents.self, from: data)
        else { return [] }
        return c.cookies.map(\.value)
    }

    /// What waits to be written goes with the rest: the removed sign-ins never come back.
    // Validates: FR-1354, FR-1356
    @Test func removeAllDropsWhatWaitsToBeWritten() async throws {
        let (s, _, vault) = try Self.sessions(saveEvery: 0.2)
        await s.keep([Self.cookie("a.test", "sid", "v1")])
        await s.keep([Self.cookie("a.test", "sid", "v2")])
        s.removeAll()
        #expect(vault.items[OwnSessions.account] == nil, "gone when it returns")
        try await Task.sleep(for: .milliseconds(500))
        await s.flush()
        #expect(vault.items[OwnSessions.account] == nil)
    }

    // Validates: FR-1356
    @Test func aFailedWriteIsTriedAgainAndToldOnce() async throws {
        let told = CookieWatchTests.Told()
        let vault = MemoryVault()
        vault.failWrites = true
        let (s, _, _) = try Self.sessions(vault: vault, record: { told.add($0) })
        await s.keep([Self.cookie("a.test")])
        await s.flush()
        #expect(told.lines.filter { $0.contains("couldn't be saved") }.count == 1, "\(told.lines)")
        #expect(await s.kept().count == 1, "still kept in memory")
        vault.failWrites = false
        await s.flush()
        #expect(Self.stored(vault) == ["v1"] && told.lines.last?.contains("saved again") == true, "\(told.lines)")
    }

    @Test func registeredNames() {
        #expect(PublicSuffix.registrable("na.account.amazon.com") == "amazon.com")
        #expect(PublicSuffix.registrable("amazon.com") == "amazon.com")
        #expect(PublicSuffix.registrable("www.bbc.co.uk") == "bbc.co.uk")
        #expect(PublicSuffix.registrable("app.herokuapp.com") == "app.herokuapp.com")
    }

    // Validates: FR-1353
    @Test func anUnreadableItemIsNeverWrittenOver() async throws {
        let vault = MemoryVault()
        vault.items[OwnSessions.account] = Data("{}".utf8)
        vault.unreadable = [OwnSessions.account]
        let (s, _, _) = try Self.sessions(vault: vault)
        await s.keep([Self.cookie("a.test")])
        #expect(vault.changes.isEmpty)
    }

    // Validates: FR-1354
    @Test func removeAllDeletesTheItem() async throws {
        let (s, _, vault) = try Self.sessions()
        await s.keep([Self.cookie("a.test")])
        s.removeAll()
        #expect(await s.kept().isEmpty && vault.items[OwnSessions.account] == nil)
    }
}

/// The browser's side (FR-1350, FR-1351, FR-1353 to FR-1355), on the real WebKit view.
@MainActor @Suite struct OwnSessionsBrowserTests {
    nonisolated static func safari(_ domain: String, _ name: String, _ value: String) -> SafariCookies.Cookie {
        SafariCookies.Cookie(
            domain: domain, name: name, path: "/", value: value, secure: true, httpOnly: false,
            expires: Date().addingTimeInterval(30 * 86400))
    }

    nonisolated static let safariCookies = [
        safari("a.test", "safari_a", "1"), safari(".g.test", "safari_g", "1"), safari("b.test", "safari_b", "1"),
    ]

    func pages(locked: Bool, sessions: OwnSessions) -> OwnPages {
        OwnPages(cookies: { Self.safariCookies }, isLocked: { locked }, record: { _ in }, sessions: sessions)
    }

    func cookies(_ own: OwnPages, _ name: String) async throws -> String {
        try await own.page(name).run("document.cookie")
    }

    // Validates: FR-1350
    @Test func noCopyOfSafarisCookiesReachesAnOwnSite() async throws {
        let (s, _, _) = try OwnSessionsTests.sessions(clock: .live())
        let own = pages(locked: true, sessions: s)
        defer { own.closeAll() }
        let a = try await own.open(html: "<p>a</p>", base: URL(string: "https://www.a.test/")!)
        #expect(try await cookies(own, a) == "", "no copy for a site Latchkey signs in to itself")
        let www = try await own.open(html: "<p>g</p>", base: URL(string: "https://www.g.test/")!)
        #expect(!(try await cookies(own, www)).contains("safari_g"), "nor a wider domain's cookie that reaches one")
        let b = try await own.open(html: "<p>b</p>", base: URL(string: "https://b.test/")!)
        #expect(try await cookies(own, b).contains("safari_b"), "other sites take Safari's while locked, as before")
    }

    // Validates: FR-1353
    @Test func keptSignInsComeBackInANewStore() async throws {
        let (s, _, _) = try OwnSessionsTests.sessions(clock: .live())
        await s.keep([
            OwnSessionsTests.cookie(
                "a.test", "own_a", "kept", expires: Date().addingTimeInterval(86400), httpOnly: false)
        ])
        let own = pages(locked: false, sessions: s)
        defer { own.closeAll() }
        let a = try await own.open(html: "<p>a</p>", base: URL(string: "https://a.test/")!)
        #expect(try await cookies(own, a) == "own_a=kept")
    }

    /// The Mac goes to sleep, or Latchkey quits, when a page's view is made but the kept sign-ins
    /// aren't in its store yet: the empty store isn't taken for every site having signed out
    /// (security review 2026-12-26).
    // Validates: FR-1353, FR-1356
    @Test func aStoreNotFilledYetDropsNothing() async throws {
        let (s, _, vault) = try OwnSessionsTests.sessions(clock: .live())
        await s.keep([Self.keptA])
        let own = pages(locked: false, sessions: s)
        defer { own.closeAll() }
        let b = try own.make()
        _ = await b.view()  // the store is in use, so it answers
        await own.saveSignIns(within: .seconds(5))
        #expect(await s.kept().map(\.value) == ["kept"])
        #expect(OwnSessionsTests.stored(vault) == ["kept"])
        let a = try await own.open(html: "<p>a</p>", base: URL(string: "https://a.test/")!)
        #expect(try await cookies(own, a) == "own_a=kept")
    }

    /// An unlock during a fill: the store is whole only when the last of the two is done, and the
    /// second never works on the store beside the first (security review 2026-12-26).
    // Validates: FR-1353
    @Test func fillsComeOneAfterAnotherAndOnlyTheLastMakesTheStoreWhole() async throws {
        let (s, _, _) = try OwnSessionsTests.sessions(clock: .live())
        let own = pages(locked: false, sessions: s)
        defer { own.closeAll() }
        let store = await (try own.make()).view().configuration.websiteDataStore
        var events: [String] = []
        let first = Task {
            await own.fill(store) {
                events.append("first begins")
                try? await Task.sleep(for: .milliseconds(300))
                events.append("first ends")
                return true
            }
        }
        while events.isEmpty { await Task.yield() }
        let second = Task {
            await own.fill(store) {
                events.append("second begins, whole: \(own.whole())")
                try? await Task.sleep(for: .milliseconds(300))
                events.append("second ends, whole: \(own.whole())")
                return true
            }
        }
        await first.value
        await second.value
        #expect(
            events == ["first begins", "first ends", "second begins, whole: false", "second ends, whole: false"])
        #expect(own.whole())
    }

    /// A copy of Safari's cookies waits for the store's answer; an unlock in that wait forgets the
    /// marks of what was copied, and allows no copy any more (security review 2026-12-26).
    // Validates: FR-1353
    @Test func aCopyAfterAnUnlockIsMarkedOrNotMade() async throws {
        final class Asked { var times = 0 }
        for allowedAfterTheWait in [true, false] {
            let asked = Asked()
            let store = WKWebsiteDataStore.nonPersistent()
            let b = LockedBrowser(
                cookies: { Self.safariCookies }, store: store,
                mayCopy: {
                    asked.times += 1
                    if asked.times == 1 { return true }
                    // As the unlock's wipe does, once, during the wait.
                    if asked.times == 2 { LockedBrowser.forgetCopied(in: store.httpCookieStore) }
                    return allowedAfterTheWait
                })
            defer { b.discard() }
            _ = try await b.open(html: "<p>b</p>", base: URL(string: "https://b.test/")!)
            let copied = try await b.run("document.cookie").contains("safari_b")
            #expect(copied == allowedAfterTheWait)
            if allowedAfterTheWait {
                #expect(LockedBrowser.copied(in: store.httpCookieStore).contains("b.test"))
            }
        }
    }

    static var keptA: HTTPCookie {
        OwnSessionsTests.cookie(
            "a.test", "own_a", "kept", expires: Date().addingTimeInterval(86400), httpOnly: false)
    }

    /// Pages opened while Sign-in was Off have none of the kept sign-ins; turned On, the next change
    /// must put them in, not drop them (security review 2026-12-26).
    // Validates: FR-1353, FR-1354
    @Test func turningSignInOnWithPagesOpenDropsNothing() async throws {
        let (s, _, _) = try OwnSessionsTests.sessions(clock: .live())
        await s.keep([Self.keptA])
        s.on = { false }
        let own = pages(locked: false, sessions: s)
        defer { own.closeAll() }
        let a = try await own.open(html: "<p>a</p>", base: URL(string: "https://a.test/")!)
        #expect(try await cookies(own, a) == "")
        s.on = { true }
        _ = try await own.page(a).run("document.cookie = 'own_new=set; max-age=86400; path=/; secure'; 'ok'")
        var kept: [String] = []
        for _ in 0..<100 where kept.count < 2 {
            try await Task.sleep(for: .milliseconds(100))
            kept = await s.kept().map(\.name).sorted()
        }
        #expect(kept == ["own_a", "own_new"])
        #expect(try await cookies(own, a).contains("own_a=kept"))
    }

    // Validates: FR-1353
    @Test func whatTheSiteSetsIsKept() async throws {
        let (s, _, _) = try OwnSessionsTests.sessions(clock: .live())
        let own = pages(locked: false, sessions: s)
        defer { own.closeAll() }
        let a = try await own.open(html: "<p>a</p>", base: URL(string: "https://a.test/")!)
        _ = try await own.page(a).run("document.cookie = 'own_a=set; max-age=86400; path=/; secure'; 'ok'")
        #expect(try await cookies(own, a) == "own_a=set", "the page set it")
        var kept: [HTTPCookie] = []
        for _ in 0..<40 where kept.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
            kept = await s.kept()
        }
        #expect(kept.map(\.name) == ["own_a"])
    }

    // Validates: FR-1354
    @Test func unlockingDropsOnlyTheCopies() async throws {
        let (s, _, _) = try OwnSessionsTests.sessions(clock: .live())
        final class Lock: @unchecked Sendable { var on = true }
        let lock = Lock()
        let own = OwnPages(cookies: { Self.safariCookies }, isLocked: { lock.on }, record: { _ in }, sessions: s)
        defer { own.closeAll() }
        let b = try await own.open(html: "<p>b</p>", base: URL(string: "https://b.test/")!)
        let a = try await own.open(html: "<p>a</p>", base: URL(string: "https://a.test/")!)
        _ = try await own.page(a).run("document.cookie = 'own_a=mine; max-age=86400; path=/; secure'; 'ok'")
        #expect(try await cookies(own, b).contains("safari_b"))
        lock.on = false
        await own.forgetCopiesIfUnlocked()
        // The page's own process hears of it a moment after the store let the cookies go.
        var left = try await cookies(own, b)
        for _ in 0..<100 where left != "" {
            try await Task.sleep(for: .milliseconds(50))
            left = try await cookies(own, b)
        }
        #expect(left == "", "the copy of Safari's went: \(left)")
        #expect(try await cookies(own, a) == "own_a=mine", "Latchkey's own sign-in stayed")
    }

    /// Security review 2026-11-21: a copy of Safari's taken while a site wasn't Latchkey's own
    /// (before an export named it, or after a fallback) is never kept once it becomes own.
    // Validates: FR-1353
    @Test func aCopyTakenBeforeTheSiteBecameOwnIsNeverKept() async throws {
        let store = SignInStore(vault: MemoryVault())
        try store.replace(with: [OwnSessionsTests.a], at: OwnSessionsTests.imported)
        let s = OwnSessions(signIns: store, vault: MemoryVault())
        s.on = { true }
        let own = pages(locked: true, sessions: s)
        defer { own.closeAll() }
        let b = try await own.open(html: "<p>b</p>", base: URL(string: "https://b.test/")!)
        #expect(try await cookies(own, b).contains("safari_b"), "b.test isn't Latchkey's own yet: a copy")
        // The next export holds a password for b.test too.
        try store.replace(
            with: [OwnSessionsTests.a, SavedSignIn(title: "B", site: "b.test", user: "bo", password: "pw", otp: nil)],
            at: OwnSessionsTests.imported.addingTimeInterval(60))
        #expect(s.isOwn("b.test"))
        // The store took a copy for b.test: nothing of b.test from it is kept, whatever its name
        // (a site may renew a copied session under a new one).
        _ = try await own.page(b).run("document.cookie = 'own_b=mine; max-age=86400; path=/; secure'; 'ok'")
        try await Task.sleep(for: .milliseconds(1500))
        let after = await s.kept()
        #expect(!after.contains { $0.domain.contains("b.test") }, "\(after.map(\.name))")
        // A new store (no copy in it; unlocked, so none is taken) keeps what the site sets.
        own.closeAll()
        let fresh = pages(locked: false, sessions: s)
        defer { fresh.closeAll() }
        let again = try await fresh.open(html: "<p>b</p>", base: URL(string: "https://b.test/")!)
        _ = try await fresh.page(again).run("document.cookie = 'own_b=fresh; max-age=86400; path=/; secure'; 'ok'")
        var kept: [String] = []
        for _ in 0..<40 where kept.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
            kept = await s.kept().map(\.name)
        }
        #expect(kept == ["own_b"])
    }

    // Validates: FR-1353
    @Test func aCopyForASiteNeverDropsWhatWasKeptThere() async throws {
        let (s, _, _) = try OwnSessionsTests.sessions(clock: .live())
        await s.keep([OwnSessionsTests.cookie("a.test", "own_a", "kept", expires: Date().addingTimeInterval(86400))])
        await s.keep([OwnSessionsTests.cookie("a.test", "own_a", "other")], copied: ["a.test"])
        #expect(await s.kept().map(\.value) == ["kept"])
    }

    // Validates: FR-1355
    @Test func theAnswerSaysLatchkeySignsInItself() async throws {
        let (s, _, _) = try OwnSessionsTests.sessions(clock: .live())
        let own = pages(locked: false, sessions: s)
        defer { own.closeAll() }
        let a = try await own.open(html: "<p>a</p>", base: URL(string: "https://a.test/")!)
        let site = try own.page(a).ownSite
        #expect(site == "a.test")
        let line = BrowserCapability.ownBrowser(a, signedIn: false, own: site)
        #expect(
            line.contains("with Latchkey's own sign-in for a.test") && !line.contains("without the owner's sign-ins"))
        // Problem report 2026-11-26 (0.8.249, unlocked): a portal opened signed out, and the first
        // answer named only logins_fill, though sign_in_again would have moved the page into
        // Safari, where the owner was signed in (FR-1355).
        #expect(line.contains("browser_look sign_in_again moves the page into a Safari tab of yours"), "\(line)")
    }
}
