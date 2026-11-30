import Foundation
import Testing

@testable import Latchkey

/// Spec 005 FR-455 to FR-459 (decided 2026-11-15: "when computer is unlocked, if it's a site that
/// would require my sign-in, use my real browser. otherwise use your own"; and while locked, copy
/// the sign-ins, a sign-out being a side effect). Target rotates its refresh token when a copy
/// uses it, which signed Safari out (Latchkey's log, 19:23:58 that evening).
@MainActor @Suite struct SignInRoutingTests {
    let base = URL(string: "https://test.example/")!

    nonisolated static func cookie(_ domain: String, _ name: String, httpOnly: Bool, days: Double)
        -> SafariCookies.Cookie
    {
        SafariCookies.Cookie(
            domain: domain, name: name, path: "/", value: "v", secure: true, httpOnly: httpOnly,
            expires: Date().addingTimeInterval(days * 86400))
    }

    final class Flag {
        var value: Bool
        init(_ v: Bool) { value = v }
    }

    func tools(_ fake: FakeSafariTabs, own: OwnPages) -> [String: ToolEntry] {
        let b = SafariBrowser(scripts: fake, settleLimit: .seconds(3))
        let all = BrowserCapability.readTools(browser: b, own: own) + BrowserCapability.writeTools(browser: b, own: own)
        return Dictionary(uniqueKeysWithValues: all.map { ($0.tool.name, $0) })
    }

    /// The page name an answer gave, like p4k2.
    static func pageName(_ text: String) -> String? {
        let plain = text.replacingOccurrences(of: "\\\"", with: "\"")  // the answer as JSON text
        guard let r = plain.range(of: #"page "p[a-z0-9]{4}""#, options: .regularExpression) else { return nil }
        return String(plain[r].dropFirst(6).dropLast())
    }

    private func cookies(_ pages: OwnPages, _ name: String, until wanted: (String) -> Bool) async throws -> String {
        var seen = ""
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            seen = try await pages.page(name).run("document.cookie")
            if wanted(seen) { break }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        return seen
    }

    /// FR-455 (amended 2026-11-24: "all actions should default to the background browser
    /// actually, unless the user wants to see whatever's going on"): while unlocked, a site the
    /// owner is signed in to in Safari opens in Latchkey's own browser unless Claude asks to show
    /// it; while locked, show_in_safari opens nothing in Safari and says why.
    // Validates: FR-455, FR-474
    @Test func pagesOpenInTheBackgroundBrowserUnlessShown() async throws {
        let fake = FakeSafariTabs()
        let locked = Flag(false)
        let own = OwnPages(
            cookies: { [Self.cookie(".shop.example", "session", httpOnly: true, days: 30)] },
            isLocked: { locked.value })
        defer { own.closeAll() }
        let t = tools(fake, own: own)
        let r = await t["browser_look"]!.handler(.object(["url": .string("about:blank")]))
        #expect(!r.isError, "\(r.content.jsonText)")
        #expect(fake.windows[0].tabs.count == 2, "no Safari tab")
        #expect(r.content.jsonText.contains("From Latchkey's own browser"), "\(r.content.jsonText)")
        locked.value = true
        let shown = await t["browser_look"]!.handler(
            .object(["url": .string("about:blank"), "show_in_safari": .bool(true)]))
        #expect(!shown.isError, "\(shown.content.jsonText)")
        #expect(fake.windows[0].tabs.count == 2, "locked: no Safari tab")
        #expect(shown.content.jsonText.contains("nobody can watch"), "\(shown.content.jsonText)")
    }

    /// The case of the report: a signed-in site, unlocked, without show_in_safari, never reaches
    /// Safari (the open is refused in a test without network only after the choice is made).
    // Validates: FR-474
    @Test func aSignedInSiteIsNotMovedToSafariOnItsOwn() async throws {
        let fake = FakeSafariTabs()
        let own = OwnPages(
            cookies: { [Self.cookie(".shop.example", "session", httpOnly: true, days: 30)] }, isLocked: { false })
        defer { own.closeAll() }
        let look = tools(fake, own: own)["browser_look"]!
        _ = await look.handler(.object(["url": .string("https://www.shop.example/cart")]))
        #expect(fake.windows[0].tabs.count == 2, "no Safari tab of Claude's")
    }

    /// FR-456: while the Mac is unlocked, Claude's pages in Latchkey's own browser take none of
    /// Safari's cookies; while locked they do (FR-441); at unlock the copies are dropped (FR-458).
    // Validates: FR-441, FR-456, FR-458
    @Test func copiesOnlyWhileLockedAndForgottenAtUnlock() async throws {
        let jar = LockedBrowserTests.Jar()
        jar.set(["sid": "one"])
        let locked = Flag(false)
        let pages = OwnPages(cookies: { jar.cookies }, isLocked: { locked.value }, record: { _ in })
        defer { pages.closeAll() }
        let first = try await pages.open(html: "<p>Hi</p>", base: base)
        #expect(try await pages.page(first).run("document.cookie") == "", "unlocked: nothing copied")
        locked.value = true
        let second = try await pages.open(html: "<p>Hi</p>", base: base)
        #expect(try await cookies(pages, second) { $0.contains("sid=one") }.contains("sid=one"), "locked: copied")
        locked.value = false
        await pages.forgetCopiesIfUnlocked()
        let after = try await cookies(pages, second) { !$0.contains("sid=") }
        #expect(!after.contains("sid="), "unlocked again: the copy is gone: \(after)")
    }

    /// FR-455: with show_in_safari, a page opens in a background Safari tab of Claude's; later
    /// calls by its name work there; a url with its name loads in the same tab; close closes it.
    // Validates: FR-413, FR-419, FR-455, FR-474
    @Test func aShownPageOpensInASafariTabOfClaudesWhileUnlocked() async throws {
        let fake = FakeSafariTabs()
        let own = OwnPages(
            cookies: { [Self.cookie(".shop.example", "session", httpOnly: true, days: 30)] }, isLocked: { false })
        defer { own.closeAll() }
        let t = tools(fake, own: own)
        let r = await t["browser_look"]!.handler(
            .object(["url": .string("https://www.shop.example/cart"), "show_in_safari": .bool(true)]))
        #expect(!r.isError, "\(r.content.jsonText)")
        #expect(fake.windows[0].tabs.count == 3)
        #expect(fake.windows[0].tabs.last?.url == "https://www.shop.example/cart")
        #expect(fake.userWindow.current == 1, "the owner's front tab stays in front")
        let text = r.content.jsonText
        #expect(text.contains("Safari tab of Claude's"), "\(text)")
        let name = try #require(Self.pageName(text), "\(text)")

        let before = fake.windows[0].tabs[2].scriptsRun
        let read = await t["browser_look"]!.handler(.object(["page": .string(name)]))
        #expect(!read.isError, "\(read.content.jsonText)")
        #expect(fake.windows[0].tabs[2].scriptsRun > before, "read in Claude's Safari tab")
        #expect(fake.windows[0].tabs[0].scriptsRun == 0 && fake.windows[0].tabs[1].scriptsRun == 0)
        #expect(own.listing().contains(name))

        // FR-413: clicks, typing and scripts run in Claude's tab behind the owner's front one.
        for args: [String: JSONValue] in [
            ["action": .string("click"), "ref": .string("e1")],
            ["action": .string("type"), "ref": .string("e2"), "text": .string("socks")],
            ["action": .string("script"), "code": .string("1 + 1")],
        ] {
            let r = await t["browser_act"]!.handler(.object(args.merging(["page": .string(name)]) { a, _ in a }))
            #expect(!r.isError, "\(args): \(r.content.jsonText)")
        }
        #expect(fake.userWindow.current == 1, "the owner's front tab is still in front")
        #expect(fake.windows[0].tabs[0].scriptsRun == 0 && fake.windows[0].tabs[1].scriptsRun == 0)

        let again = await t["browser_look"]!.handler(
            .object(["url": .string("https://www.shop.example/orders"), "page": .string(name)]))
        #expect(!again.isError, "\(again.content.jsonText)")
        #expect(fake.windows[0].tabs.count == 3 && fake.windows[0].tabs[2].url == "https://www.shop.example/orders")

        let closed = await t["browser_act"]!.handler(.object(["action": .string("close"), "page": .string(name)]))
        #expect(!closed.isError, "\(closed.content.jsonText)")
        #expect(fake.windows[0].tabs.count == 2)
        #expect(!own.listing().contains(name))
    }

    /// While the Mac is locked, Claude's page takes Safari's sign-in for its site, and its answers
    /// say a site may sign the owner out in Safari; unlocked, they say it has none of Safari's.
    // Validates: FR-457
    @Test func whileLockedAPageHasSafarisSignInAndSaysItMaySignTheOwnerOut() async throws {
        let jar = LockedBrowserTests.Jar()
        jar.set(["sid": "one"])
        let locked = Flag(true)
        let own = OwnPages(cookies: { jar.cookies }, isLocked: { locked.value }, record: { _ in })
        defer { own.closeAll() }
        let name = try await own.open(html: "<p>Hi</p>", base: base)
        #expect(try await cookies(own, name) { $0.contains("sid=one") }.contains("sid=one"), "Safari's sign-in")
        let look = tools(FakeSafariTabs(), own: own)["browser_look"]!
        let r = await look.handler(.object(["page": .string(name)]))
        #expect(!r.isError, "\(r.plainText)")
        #expect(r.plainText.contains("signed in with a copy of Safari's sign-ins"), "\(r.plainText)")
        #expect(r.plainText.contains("a site may sign the owner out in Safari"), "\(r.plainText)")
        locked.value = false
        let unlocked = await look.handler(.object(["page": .string(name)]))
        #expect(unlocked.plainText.contains("without the owner's sign-ins"), "\(unlocked.plainText)")
    }

    /// FR-459: while unlocked, sign_in_again moves a page of Latchkey's own browser into a Safari
    /// tab of Claude's at the same address, under the same name.
    // Validates: FR-459
    @Test func signingInAgainWhileUnlockedMovesThePageIntoSafari() async throws {
        let fake = FakeSafariTabs()
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let name = try await own.open(html: "<p>Signed out</p>", base: URL(string: "https://www.shop.example/")!)
        let r = await tools(fake, own: own)["browser_look"]!.handler(
            .object(["sign_in_again": .bool(true), "page": .string(name)]))
        #expect(!r.isError, "\(r.content.jsonText)")
        #expect(fake.windows[0].tabs.count == 3)
        #expect(fake.windows[0].tabs.last?.url == "https://www.shop.example/")
        #expect(r.content.jsonText.contains("Safari tab of Claude's"))
        #expect(own.safariPage(name) != nil, "the same name, now in Safari")
    }

    /// FR-459a (problem report of 2026-11-29): a move into Safari whose new tab doesn't answer
    /// leaves no tab behind. The tab stayed open under no page name, and Claude found it listed as
    /// the owner's, though the answer had said nothing was done.
    // Validates: FR-459a
    @Test func aMoveWhoseNewTabDoesntAnswerLeavesNoTabBehind() async throws {
        let fake = FakeSafariTabs()
        fake.newTabUnanswered = true
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let name = try await own.open(html: "<p>Signed out</p>", base: URL(string: "https://www.shop.example/")!)
        let before = fake.windows[0].tabs.map(\.url)
        let r = await tools(fake, own: own)["browser_look"]!.handler(
            .object(["sign_in_again": .bool(true), "page": .string(name)]))
        #expect(r.isError, "\(r.content.jsonText)")
        #expect(fake.windows[0].tabs.map(\.url) == before, "no tab of Claude's left behind")
        #expect(own.safariPage(name) == nil, "the page stays in Latchkey's own browser")
        #expect(try await own.page(name).run("document.body.innerText").contains("Signed out"))
    }

    /// Spec 013 FR-1374 (decided 2026-11-22: Claude decides, "Decide fresh each time"): a page of a
    /// site Latchkey signs in to itself moves into Safari when Claude asks, while unlocked; the
    /// next page of that site opens in Latchkey's own browser again.
    // Validates: FR-1351, FR-1374
    @Test func signingInAgainOnAnOwnSiteMovesThatPageIntoSafari() async throws {
        let fake = FakeSafariTabs()
        let signIns = SignInStore(vault: MemoryVault())
        try signIns.replace(with: [SignInFillTests.ann], at: Date(timeIntervalSince1970: 1_800_000_000))
        let sessions = OwnSessions(signIns: signIns, vault: MemoryVault())
        sessions.on = { true }
        let own = OwnPages(cookies: { [] }, isLocked: { false }, record: { _ in }, sessions: sessions)
        defer { own.closeAll() }
        let name = try await own.open(html: "<p>Sign in</p>", base: URL(string: "https://a.test/login")!)
        let r = await tools(fake, own: own)["browser_look"]!.handler(
            .object(["sign_in_again": .bool(true), "page": .string(name)]))
        #expect(!r.isError, "\(r.content.jsonText)")
        #expect(own.safariPage(name) != nil, "the same name, now in Safari")
        #expect(fake.windows[0].tabs.last?.url == "https://a.test/login")
        _ = await tools(fake, own: own)["browser_look"]!.handler(.object(["url": .string("https://a.test/other")]))
        #expect(fake.windows[0].tabs.count == 3, "nothing remembered: the next page starts in Latchkey's own")
    }
}
