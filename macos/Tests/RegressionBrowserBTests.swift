import Foundation
import Testing

@testable import Latchkey

/// Regression cases of the browser (docs/regression-coverage.md, regressions-browser),
/// batch B. Real WebKit pages given as text, and the stand-in Safari of BrowserTabTests.
@MainActor @Suite struct RegressionBrowserBTests {
    func tools(_ fake: FakeSafariTabs, own: OwnPages) -> [String: ToolEntry] {
        let b = SafariBrowser(scripts: fake, settleLimit: .seconds(3))
        let all = BrowserCapability.readTools(browser: b, own: own) + BrowserCapability.writeTools(browser: b, own: own)
        return Dictionary(uniqueKeysWithValues: all.map { ($0.tool.name, $0) })
    }

    /// regressions.browser_click_changed_nothing_said (Gmail): a click that did nothing
    /// was answered as a plain success, so Claude retried blind. browser_act click on a link the
    /// page cancels says nothing changed and what to try next; a click that changes the page
    /// doesn't.
    @Test func aClickThatChangesNothingSaysSoAndWhatToTryNext() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let t = tools(FakeSafariTabs(), own: own)
        let name = try await own.open(
            html: """
                <title>Inert</title><a href="#" id="lki" onclick="return false">Latchkey inert</a>
                <button onclick="document.getElementById('out').textContent = 'done'">Latchkey live</button>
                <p id="out"></p>
                """, base: URL(string: "https://test.example/")!)
        let page = try await own.page(name).read(offset: 0)
        let inert = try #require(page.elements.first { $0.label.contains("Latchkey inert") }, "\(page.elements)")
        let live = try #require(page.elements.first { $0.label.contains("Latchkey live") })

        let r = await t["browser_act"]!.handler(
            .object(["action": .string("click"), "ref": .string(inert.ref), "page": .string(name)]))
        #expect(!r.isError, "\(r.plainText)")
        #expect(r.plainText.contains("Nothing on the page changed after the click"), "\(r.plainText)")
        #expect(r.nothingChanged, "counted for problem reports (FR-1470)")
        #expect(r.plainText.contains("Try key Enter or Space"), "names what to try next: \(r.plainText)")

        let ok = await t["browser_act"]!.handler(
            .object(["action": .string("click"), "ref": .string(live.ref), "page": .string(name)]))
        #expect(!ok.isError, "\(ok.plainText)")
        #expect(ok.plainText.contains("done"), "\(ok.plainText)")
        #expect(!ok.plainText.contains("Nothing on the page changed"), "\(ok.plainText)")
        #expect(!ok.nothingChanged)
    }

    /// A problem report (2026-12-03, app 0.8.290, Mac unlocked): three clicks on an account in
    /// a sign-in picker, in a Safari tab of Claude's in the background, each reached the page (it
    /// asked its server what came next), but the page never drew its next view, and each answer
    /// said only that nothing changed. The page was hidden, where Safari draws no frames. A
    /// reading says whether the page is hidden, and a click that changed nothing on a hidden page
    /// says that too, as a fact for Claude to judge.
    // Validates: FR-465a
    @Test func aClickThatChangedNothingOnAHiddenPageSaysThePageIsHidden() async throws {
        func page(_ hidden: String?) throws -> PageScripts.Page {
            let h = hidden.map { ", \"hidden\": \($0)" } ?? ""
            return try PageScripts.decode(
                "{\"title\": \"Pick an account\", \"url\": \"https://login.example/\", \"total\": 4, \"text\": \"Pick\", \"elements\": []\(h)}"
            )
        }
        let plain = PageScripts.unchangedNote(after: try page("false"), inSafari: true)
        let hidden = PageScripts.unchangedNote(after: try page("true"), inSafari: true)
        #expect(hidden.hasPrefix(plain), "\(hidden)")
        #expect(hidden.contains("The page says it is hidden (document.hidden)"), "\(hidden)")
        #expect(!plain.contains("hidden"))
        #expect(!PageScripts.unchangedNote(after: try page(nil), inSafari: true).contains("hidden"))
        // Latchkey's own browser shows its pages (FR-467): its pages never get the sentence.
        #expect(PageScripts.unchangedNote(after: try page("true"), inSafari: false) == plain)
        // A page that redefines document.hidden doesn't make the read fail (security review
        // 2026-12-02).
        #expect(try page("\"x\"").hidden == nil)
        // The read itself says whether the page is hidden (Latchkey's own browser shows its pages).
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let name = try await own.open(html: "<title>T</title><p>x</p>", base: URL(string: "https://test.example/")!)
        let read = try await own.page(name).read(offset: 0)
        #expect(read.hidden == false, "\(String(describing: read.hidden))")
    }

    /// regressions.browser_tabs_left_open (decided 2026-11-21: "you've left all the browser tabs
    /// open"): a page whose Safari tab is gone couldn't be closed and stayed listed for ever. Now
    /// closing it says so, and the page is forgotten. (Closing Claude's tabs at quit:
    /// BrowserOwnerTabTests.claudesSafariTabsCloseAtQuit.)
    // Validates: FR-460
    @Test func aPageWhoseSafariTabIsGoneIsForgottenWhenClosed() async throws {
        let fake = FakeSafariTabs()
        let own = OwnPages(
            cookies: { [SignInRoutingTests.cookie(".shop.example", "session", httpOnly: true, days: 30)] },
            isLocked: { false })
        defer { own.closeAll() }
        let t = tools(fake, own: own)
        let opened = await t["browser_look"]!.handler(
            .object(["url": .string("https://www.shop.example/cart"), "show_in_safari": .bool(true)]))
        #expect(!opened.isError, "\(opened.content.jsonText)")
        let name = try #require(SignInRoutingTests.pageName(opened.content.jsonText), "\(opened.content.jsonText)")
        #expect(fake.windows[0].tabs.count == 3 && own.listing().contains(name))

        fake.ownerCloses(tab: 3)  // Claude's tab is closed in Safari itself
        let closed = await t["browser_act"]!.handler(.object(["action": .string("close"), "page": .string(name)]))
        #expect(closed.plainText.contains("forgot the page"), "\(closed.plainText)")
        #expect(!own.listing().contains(name), "no longer listed")
        #expect(fake.ownerTabs.map(\.url) == ["https://mail.example.com/", "https://news.example.com/"])
    }

    /// safari_lost_tab_still_listed (2026-11-27): a Safari
    /// tab of Claude's that Latchkey lost (a script sent it to another site; here its tab was
    /// closed) answered "That page isn't open", yet the tab list kept naming it Claude's page with
    /// its old address. A call that loses the tab now forgets the page.
    // Validates: FR-460
    @Test func aSafariPageWhoseTabWasLostLeavesTheList() async throws {
        let fake = FakeSafariTabs()
        let own = OwnPages(
            cookies: { [SignInRoutingTests.cookie(".shop.example", "session", httpOnly: true, days: 30)] },
            isLocked: { false })
        defer { own.closeAll() }
        let t = tools(fake, own: own)
        let opened = await t["browser_look"]!.handler(
            .object(["url": .string("https://www.shop.example/cart"), "show_in_safari": .bool(true)]))
        let name = try #require(SignInRoutingTests.pageName(opened.content.jsonText), "\(opened.content.jsonText)")
        #expect(own.listing().contains(name))

        fake.ownerCloses(tab: 3)  // the tab is gone from where Latchkey left it
        let read = await t["browser_look"]!.handler(.object(["page": .string(name)]))
        #expect(read.isError, "\(read.plainText)")
        #expect(read.plainText.contains("may still be open in Safari"), "Claude is told: \(read.plainText)")
        #expect(!own.listing().contains(name), "a lost page isn't listed as Claude's: \(own.listing())")
        let tabs = await t["browser_look"]!.handler(.object(["tabs": .bool(true)]))
        #expect(!tabs.plainText.contains("\"\(name)\""), "\(tabs.plainText)")
    }
}
