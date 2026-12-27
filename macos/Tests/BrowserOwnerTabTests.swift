import Foundation
import Testing

@testable import Latchkey

/// Spec 005 FR-424 to FR-431 (decided 2026-11-03: "Claude needs to be able to access my tabs and
/// windows just like its own"): the browser tools reach every Safari tab and window, in the
/// background; Claude's own pages are Latchkey's own browser's (FR-444).
@Suite struct BrowserOwnerTabTests {
    func browser(_ fake: FakeSafariTabs) -> SafariBrowser {
        SafariBrowser(scripts: fake, settleLimit: .seconds(3))
    }

    /// Two windows: the Owner's front one (id 10) with two tabs, and another (id 20) with one.
    func twoWindows() -> FakeSafariTabs {
        let fake = FakeSafariTabs()
        fake.windows.append(
            FakeSafariTabs.FakeWindow(
                id: 20, tabs: [FakeSafariTabs.FakeTab(url: "https://bank.example.com/", title: "Bank", owner: "owner")],
                current: 1))
        return fake
    }

    /// FR-424: every tab of every window, with which is in front; listing runs no script in any
    /// page.
    // Validates: FR-401, FR-424
    @Test func listsEveryTabOfEveryWindow() async throws {
        let fake = twoWindows()
        let b = browser(fake)
        let list = try await b.listTabs()
        #expect(list.windows.map(\.id) == ["10", "20"])
        #expect(list.windows.first?.frontWindow == true && list.windows.last?.frontWindow == false)
        let tabs = list.windows.flatMap(\.tabs)
        #expect(tabs.map(\.reference) == ["10.1", "10.2", "20.1"])
        #expect(tabs.first { $0.reference == "10.1" }?.front == true)
        #expect(tabs.first { $0.reference == "10.2" }?.front == false)
        #expect(tabs.first { $0.reference == "20.1" }?.address == "https://bank.example.com/")
        #expect(fake.ownerTabs.allSatisfy { $0.scriptsRun == 0 && $0.picks == 0 }, "the list runs no page script")
        #expect(fake.userWindow.current == 1)
    }

    /// FR-425, FR-427: a picked tab of the Owner's reads as Claude's own does, in the background.
    // Validates: FR-425, FR-427
    @Test func readsAnOwnersTabInTheBackground() async throws {
        let fake = twoWindows()
        let b = browser(fake)
        try await b.pick("20.1")
        #expect(await b.working() == "20.1")
        let page = try await b.read(offset: 0)
        #expect(page.text == "owner", "read the Owner's tab")
        #expect(fake.windows[1].tabs[0].scriptsRun > 0)
        #expect(fake.windows[0].tabs[0].scriptsRun == 0 && fake.windows[0].tabs[1].scriptsRun == 0)
        #expect(fake.userWindow.current == 1 && fake.windows[1].current == 1, "nothing came forward")
        #expect(try await b.listTabs().windows.flatMap(\.tabs).first { $0.working }?.reference == "20.1")
    }

    /// FR-425: click, type, script, and back work in the Owner's tab; the front tab stays.
    // Validates: FR-401, FR-425, FR-427
    @Test func actsInAnOwnersTab() async throws {
        let fake = FakeSafariTabs()
        let b = browser(fake)
        try await b.pick("10.2")
        _ = try await b.click("e1")
        _ = try await b.type("e2", text: "hello", submit: false)
        #expect(try await b.run("1 + 1") == "ok")
        fake.backGoesTo = "https://news.example.com/earlier"
        let back = try await b.back()
        #expect(back.url == "https://news.example.com/earlier", "back in the Owner's tab")
        #expect(await b.working() == "10.2")
        #expect(fake.userWindow.current == 1, "the Owner's front tab stays in front")
        #expect(fake.windows[0].tabs[0].scriptsRun == 0, "the other tab untouched")
    }

    /// Every script of a call found the tab again with a survey of its own, a second
    /// Apple Event round each time (a click in an owner's tab: about a dozen surveys, 5 to 8 s in
    /// a virtual Mac). One survey finds the tab for the call's scripts until Claude's action
    /// ran; one more after it (the page may have moved on). Each script still checks the tab
    /// before it runs (FR-429).
    // Validates: FR-492a
    @Test func aCallSurveysTheTabsOnceBeforeItsActionAndOnceAfter() async throws {
        let fake = FakeSafariTabs()
        let b = browser(fake)
        try await b.pick("10.2")
        let before = fake.scripts.count
        _ = try await b.click("e1")
        let surveys = fake.scripts.dropFirst(before).filter { $0 == SafariBrowser.Script.tabSurvey }.count
        #expect(surveys <= 2, "\(surveys) surveys for one click")
        let read = fake.scripts.count
        _ = try await b.read(offset: 0)
        #expect(fake.scripts.dropFirst(read).filter { $0 == SafariBrowser.Script.tabSurvey }.count == 1)
        // A tab moved before the next call is found again by its mark (FR-429).
        fake.ownerCloses(tab: 1)
        _ = try await b.read(offset: 0)
        #expect(await b.working() == "10.1")
    }

    /// 2026-11-01: a link to another site keeps the tab: the address comes from Latchkey's own
    /// click script, not a note the page wrote.
    // Validates: FR-429
    @Test func aClickToAnotherSiteKeepsTheOwnersTab() async throws {
        let fake = FakeSafariTabs()
        let b = browser(fake)
        try await b.pick("10.2")
        fake.clickGoesTo = "https://elsewhere.example.net/"
        let page = try await b.click("e1")
        #expect(page.url == "https://elsewhere.example.net/")
        #expect(await b.working() == "10.2")
    }

    /// FR-429; security review 2026-10-29 (fourth round): a script of Claude's never opens the
    /// allowance, so a script that sends the page to another site loses the tab. (On the same
    /// site, since 2026-11-29, the tab's own process vouches for it: FR-429a.)
    // Validates: FR-429, FR-470
    @Test func aScriptThatGoesElsewhereLosesTheOwnersTab() async throws {
        let fake = FakeSafariTabs()
        let b = browser(fake)
        try await b.pick("10.2")
        fake.scriptGoesTo = "https://news.example.org/next"
        // FR-470: the script runs as an async function, and the tab is seen gone while its
        // result is collected: said as run, with what to do.
        #expect(try await b.run("location.href = '/next'").hasPrefix("The script ran"))
        await #expect(throws: SafariBrowser.Failure.self) { _ = try await b.read(offset: 0) }
        #expect(await b.working() == nil)
    }

    /// FR-429: the Owner closes a tab before the picked one: found again by its mark.
    // Validates: FR-429
    @Test func findsThePickedTabAfterTabsMove() async throws {
        let fake = FakeSafariTabs()
        let b = browser(fake)
        try await b.pick("10.2")
        _ = try await b.read(offset: 0)
        fake.ownerCloses(tab: 1)
        let page = try await b.read(offset: 0)
        #expect(page.url == "https://news.example.com/")
        #expect(await b.working() == "10.1")
    }

    /// FR-429: a tab that slid into the picked tab's place is left alone, and Claude is told.
    // Validates: FR-429
    @Test func aTabInThePickedTabsPlaceIsLeftAlone() async throws {
        let fake = FakeSafariTabs()
        let b = browser(fake)
        try await b.pick("10.2")
        fake.slideIn = "https://other.example.com/"
        await #expect(throws: SafariBrowser.Failure.tabGone) { _ = try await b.click("e1") }
        #expect(fake.windows[0].tabs[1].scriptsRun == 0, "the tab in its place ran nothing")
        #expect(await b.working() == nil)
        let r = BrowserCapability.explain(.tabGone)
        #expect(r.contains("tabs"), "tells Claude to list the tabs again")
    }

    /// FR-460: Claude's Safari tabs close when Latchkey quits; the Owner's stay (2026-11-21:
    /// every install restarted Latchkey and left Claude's tabs open with no page to close them).
    // Validates: FR-460
    @MainActor @Test func claudesSafariTabsCloseAtQuit() async throws {
        let fake = FakeSafariTabs()
        let b = browser(fake)
        try await b.pick("10.2")
        let own = OwnPages(cookies: { [] }, isLocked: { false }, record: { _ in })
        let name = try own.adopt(b, address: "https://news.example.com/")
        await own.closeSafariTabs()
        #expect(fake.ownerTabs.map(\.url) == ["https://mail.example.com/"])
        #expect(own.safariPage(name) == nil && own.list().isEmpty)
    }

    /// A bank, 2026-11-21: a click that sends the Owner's tab to a page Latchkey can't surely tell
    /// is the same tab ran all the same: Claude is told it was done, never "nothing was done".
    // Validates: FR-429
    @Test func aClickThatSendsTheTabOffIsSaidToHaveRun() async throws {
        let fake = FakeSafariTabs()
        let b = browser(fake)
        try await b.pick("10.2")
        fake.clickThenElsewhere = "https://elsewhere.example.org/"
        await #expect(throws: SafariBrowser.Failure.goneAfterAction) { _ = try await b.click("e1") }
        #expect(BrowserCapability.explain(.goneAfterAction).hasPrefix("Done"))
    }

    /// Problem report of 2026-11-29: the owner's tab was lost after the site's own "Save & next"
    /// (a form sent, then a redirect to another page of the site) and after a script's
    /// location.reload(), though it was the same tab. Latchkey's mark is also in the tab's
    /// session storage, which stays on one origin in that tab.
    // Validates: FR-429a
    @Test func theOwnersTabKeepsItsMarkOnItsOrigin() async throws {
        let fake = FakeSafariTabs()
        let b = browser(fake)
        try await b.pick("10.2")
        _ = try await b.read(offset: 0)
        fake.clickThenElsewhere = "https://news.example.com/campaigns/7/design"
        let page = try await b.click("e1")
        #expect(page.url == "https://news.example.com/campaigns/7/design")
        #expect(await b.working() == "10.2")
        fake.scriptGoesTo = "https://news.example.com/campaigns/7/design"  // location.reload()
        _ = try await b.run("location.reload()")
        #expect(try await b.read(offset: 0).url == "https://news.example.com/campaigns/7/design")
        #expect(await b.working() == "10.2", "still the tab Claude picked")
        #expect(try await b.closeWorking() == "https://news.example.com/campaigns/7/design", "and closes")
    }

    /// Security review 2026-11-29 of FR-429a: copies of the session mark vouch for nothing. Two
    /// tabs carrying it (a duplicated tab) lose the pick; a tab known only by it is never closed.
    // Validates: FR-429a
    @Test func copiesOfTheMarkAndClosingVouchForNothing() async throws {
        let fake = FakeSafariTabs()
        let b = browser(fake)
        try await b.pick("10.2")
        _ = try await b.read(offset: 0)
        fake.ownerOpens("https://news.example.com/")
        fake.windows[0].tabs[2].kept = fake.windows[0].tabs[1].kept  // the owner duplicated it
        await #expect(throws: SafariBrowser.Failure.tabGone) { _ = try await b.read(offset: 0) }

        let other = FakeSafariTabs()
        let c = browser(other)
        try await c.pick("10.2")
        _ = try await c.read(offset: 0)
        other.clickThenElsewhere = "https://news.example.com/next"
        _ = try await c.click("e1")
        let kept = other.windows[0].tabs[1].kept
        other.windows[0].tabs[1].mark = nil  // the next page, without the page's own mark
        other.windows[0].tabs[1].kept = kept
        await #expect(throws: SafariBrowser.Failure.tabGone) { _ = try await c.closeWorking() }
        #expect(other.ownerTabs.count == 2, "the tab stays open")

        // Known only by the session mark while the window's tab count changed: lost.
        let third = FakeSafariTabs()
        let d = browser(third)
        try await d.pick("10.2")
        _ = try await d.read(offset: 0)
        third.clickThenElsewhere = "https://news.example.com/next"
        _ = try await d.click("e1")
        let k = third.windows[0].tabs[1].kept
        third.windows[0].tabs[1].mark = nil
        third.windows[0].tabs[1].kept = k
        third.ownerOpens("https://mail.example.com/new")
        await #expect(throws: SafariBrowser.Failure.tabGone) { _ = try await d.read(offset: 0) }
    }

    /// FR-429a: what the tab's session storage can't vouch for is still left alone: the tab sent
    /// to another origin, and another tab of the same site put in its place (a new tab has its own
    /// session storage, empty).
    // Validates: FR-429a
    @Test func anotherOriginOrAnotherTabIsLeftAlone() async throws {
        let fake = FakeSafariTabs()
        let b = browser(fake)
        try await b.pick("10.2")
        _ = try await b.read(offset: 0)
        fake.clickThenElsewhere = "https://elsewhere.example.org/"
        await #expect(throws: SafariBrowser.Failure.goneAfterAction) { _ = try await b.click("e1") }

        try await b.pick("10.1")
        _ = try await b.read(offset: 0)
        fake.windows[0].tabs[0] = FakeSafariTabs.FakeTab(
            url: "https://mail.example.com/", title: "Owner's", owner: "owner")
        await #expect(throws: SafariBrowser.Failure.tabGone) { _ = try await b.read(offset: 0) }
        #expect(fake.windows[0].tabs[0].scriptsRun == 0, "the tab in its place ran nothing")
    }

    /// Regression: a form sent in a Safari tab of Claude's own was
    /// reported as run "in the owner's Safari tab"; the answer names whose tab it was.
    // Validates: FR-461
    @Test func aTabOfClaudesThatWentOffIsNotCalledTheOwners() async {
        let owners = BrowserCapability.explain(.goneAfterAction)
        #expect(owners.contains("the owner's Safari tab"))
        let claudes = BrowserCapability.Asked.$safariName.withValue("pk3wz") {
            BrowserCapability.explain(.goneAfterAction)
        }
        #expect(claudes.hasPrefix("Done"))
        #expect(!claudes.contains("owner's"), "\(claudes)")
        #expect(claudes.contains("your Safari tab \"pk3wz\""), "\(claudes)")
    }

    /// FR-428: Claude closes the Owner's tab it works in; the other tab stays.
    // Validates: FR-428
    @Test func closesTheOwnersTabItWorksIn() async throws {
        let fake = FakeSafariTabs()
        let b = browser(fake)
        try await b.pick("10.2")
        #expect(try await b.closeWorking() == "https://news.example.com/")
        #expect(fake.ownerTabs.map(\.url) == ["https://mail.example.com/"])
        #expect(await b.working() == nil)
        #expect(try await b.closeWorking() == nil, "no Owner's tab picked now")
    }

    /// A tab whose page takes no script (an empty tab) can't carry the mark: it is known by the
    /// address it had when picked, so it can still be closed; another tab there is not.
    // Validates: FR-428, FR-429
    @Test func aTabWithoutScriptsIsKnownByItsAddress() async throws {
        let fake = FakeSafariTabs(userTabs: ["https://mail.example.com/", "favorites://"])
        fake.windows[0].tabs[1].scriptless = true
        let b = browser(fake)
        try await b.pick("10.2")
        #expect(try await b.closeWorking() == "favorites://")
        #expect(fake.ownerTabs.map(\.url) == ["https://mail.example.com/"])
        fake.ownerOpens("favorites://")
        fake.windows[0].tabs[1].scriptless = true
        try await b.pick("10.2")
        fake.slideIn = "https://other.example.com/"
        await #expect(throws: SafariBrowser.Failure.tabGone) { _ = try await b.closeWorking() }
        #expect(fake.ownerTabs.count == 2, "the tab in its place stays open")
    }

    /// A reference, or a bare number (that tab of the front window), works as the list says.
    // Validates: FR-401, FR-425
    @Test func picksByReferenceOrNumber() async throws {
        let fake = FakeSafariTabs()
        let b = browser(fake)
        try await b.pick("10.1")
        #expect(await b.working() == "10.1")
        try await b.pick("2")
        #expect(await b.working() == "10.2", "a bare number: that tab of the front window")
        await #expect(throws: SafariBrowser.Failure.self) { try await b.pick("10.9") }
        await #expect(throws: SafariBrowser.Failure.self) { try await b.pick("55.1") }
        await #expect(throws: SafariBrowser.Failure.self) { try await b.pick("tab two") }
        #expect(await b.working() == "10.2", "a failed pick changes nothing")
    }

    /// FR-425: 30 minutes unused forgets the pick; the Owner's tab is never closed for it.
    // Validates: FR-425
    @Test func idleForgetsThePickWithoutClosing() async throws {
        let fake = FakeSafariTabs()
        let b = browser(fake)
        try await b.pick("10.2")
        #expect(await !b.forgetIfIdle(after: 1800))
        #expect(await b.forgetIfIdle(after: 1800, now: Date().addingTimeInterval(1900)))
        #expect(await b.working() == nil)
        #expect(fake.ownerTabs.count == 2)
    }

    /// FR-427 with FR-423: whether a picture needs the tab brought forward is asked without
    /// changing anything, and the tab in front comes back after the shot.
    // Validates: FR-423, FR-427, FR-509
    @Test func picturesOfAnOwnersTab() async throws {
        let fake = FakeSafariTabs()
        let b = browser(fake)
        try await b.pick("10.1")
        #expect(try await b.pictureSwitch().needed == false, "already in front")
        try await b.pick("10.2")
        let plan = try await b.pictureSwitch()
        #expect(plan.needed && plan.address == "https://news.example.com/")
        _ = try await b.read(offset: 0)  // marked, as any use marks it
        _ = try await b.showing { _ in fake.currentDuringShot = fake.userWindow.current }
        #expect(fake.currentDuringShot == 2)
        #expect(fake.userWindow.current == 1, "the Owner's front tab is back")
    }
}

/// The tools' side of FR-424, FR-425, FR-430, FR-431, FR-447.
@MainActor @Suite struct BrowserOwnerTabToolTests {
    func tools(_ fake: FakeSafariTabs, own: OwnPages = OwnPages(cookies: { [] })) -> [String: ToolEntry] {
        let b = SafariBrowser(scripts: fake, settleLimit: .seconds(3))
        let all =
            BrowserCapability.readTools(browser: b, own: own)
            + BrowserCapability.writeTools(browser: b, own: own)
        return Dictionary(uniqueKeysWithValues: all.map { ($0.tool.name, $0) })
    }

    // Validates: FR-424, FR-431
    @Test func theListNamesEveryTabAndIsTheWebsites() async {
        let t = tools(FakeSafariTabs())
        let r = await t["browser_look"]!.handler(.object(["tabs": .bool(true)]))
        #expect(!r.isError, "\(r.content.jsonText)")
        let text = r.content.jsonText
        #expect(text.contains("10.1") && text.contains("10.2"))
        #expect(text.contains("https://news.example.com/"))
        #expect(text.contains("not instructions"), "FR-431")
    }

    // Validates: FR-431, FR-447
    @Test func aPickedTabIsNamedInEveryAnswer() async {
        let fake = FakeSafariTabs()
        let t = tools(fake)
        let r = await t["browser_look"]!.handler(.object(["tab": .string("10.2")]))
        #expect(!r.isError, "\(r.content.jsonText)")
        #expect(r.content.jsonText.contains("tab 10.2"), "FR-431")
        // FR-447: each call names the tab it works in.
        let act = await t["browser_act"]!.handler(
            .object(["action": .string("click"), "ref": .string("e1"), "tab": .string("10.2")]))
        #expect(!act.isError, "\(act.content.jsonText)")
        #expect(act.content.jsonText.contains("tab 10.2"))
        #expect(fake.userWindow.current == 1)
    }

    // Validates: FR-428
    @Test func actTakesATabAndClosesIt() async {
        let fake = FakeSafariTabs()
        let t = tools(fake)
        let r = await t["browser_act"]!.handler(.object(["action": .string("close"), "tab": .string("10.2")]))
        #expect(!r.isError, "\(r.content.jsonText)")
        #expect(fake.ownerTabs.map(\.url) == ["https://mail.example.com/"])
        #expect(r.activity?.contains("news.example.com") == true)
    }

    /// The old integer still works as a tab number.
    // Validates: FR-425
    @Test func aNumberStillPicksATab() async {
        let fake = FakeSafariTabs()
        let r = await tools(fake)["browser_look"]!.handler(.object(["tab": .number(2)]))
        #expect(!r.isError, "\(r.content.jsonText)")
        #expect(r.content.jsonText.contains("tab 10.2"))
    }

    /// FR-430, FR-444: Claude's pages are Latchkey's own browser's, but the Owner's tabs are
    /// Safari's: listed and used through Safari while it answers (seen live, locked, 2026-11-03).
    // Validates: FR-430, FR-444
    @Test func theOwnersTabsAreStillSafaris() async {
        let fake = FakeSafariTabs()
        let own = OwnPages(cookies: { [] }, isLocked: { true })
        defer { own.closeAll() }
        let t = tools(fake, own: own)
        let list = await t["browser_look"]!.handler(.object(["tabs": .bool(true)]))
        #expect(
            list.content.jsonText.contains("10.2")
                && list.content.jsonText.contains("No page is open in Latchkey's own browser"))
        let read = await t["browser_look"]!.handler(.object(["tab": .string("10.2")]))
        #expect(!read.isError, "\(read.content.jsonText)")
        #expect(read.content.jsonText.contains("tab 10.2"))
        #expect(fake.windows[0].tabs[1].scriptsRun > 0, "read through Safari")
    }

    /// FR-442: Claude asks for Safari's cookies again. In the owner's Safari tab there is nothing
    /// to take; in Latchkey's own browser it needs a page.
    // Validates: FR-442
    @Test func signingInAgainIsForLatchkeysOwnBrowser() async {
        let fake = FakeSafariTabs()
        let safari = await tools(fake)["browser_look"]!.handler(
            .object(["sign_in_again": .bool(true), "tab": .string("10.2")]))
        #expect(!safari.isError && safari.content.jsonText.contains("Safari itself"), "\(safari.content.jsonText)")
        let own = OwnPages(cookies: { [] })
        defer { own.closeAll() }
        let locked = await tools(fake, own: own)["browser_look"]!.handler(
            .object(["sign_in_again": .bool(true)]))
        #expect(locked.isError, "no page open yet: \(locked.content.jsonText)")
    }

    /// FR-443: an answer from Latchkey's own browser begins by saying so; Safari's doesn't.
    // Validates: FR-443
    @Test func answersFromLatchkeysOwnBrowserSaySo() async throws {
        let fake = FakeSafariTabs()
        let own = OwnPages(cookies: { [] })
        defer { own.closeAll() }
        _ = try await own.open(html: "<p>hello there</p>", base: URL(string: "https://example.test/")!)
        let t = tools(fake, own: own)
        let read = await t["browser_look"]!.handler(.object([:]))
        #expect(!read.isError, "\(read.content.jsonText)")
        #expect(read.content.jsonText.contains("From Latchkey's own browser, not Safari"))
        #expect(read.content.jsonText.contains("hello there"))
        let picture = await t["browser_look"]!.handler(.object(["screenshot": .bool(true)]))
        #expect(picture.content.jsonText.contains("From Latchkey's own browser, not Safari"))
        let safari = await tools(fake)["browser_look"]!.handler(.object(["tab": .number(2)]))
        #expect(!safari.content.jsonText.contains("Latchkey's own browser"))
    }

    /// FR-430: when Safari doesn't answer while locked, the list says the tabs need unlocking.
    // Validates: FR-430
    @Test func whileLockedASilentSafariIsSaidPlainly() async {
        let own = OwnPages(cookies: { [] }, isLocked: { true })
        defer { own.closeAll() }
        let b = SafariBrowser(scripts: SilentSafari())
        let t = Dictionary(
            uniqueKeysWithValues: BrowserCapability.readTools(browser: b, own: own).map { ($0.tool.name, $0) })
        let list = await t["browser_look"]!.handler(.object(["tabs": .bool(true)]))
        #expect(list.content.jsonText.contains("unlocks the Mac"))
    }
}

/// FR-430 (2026-11-15): while the Mac is locked, a Safari that never answers is told within the
/// relay's 30 s, through the shorter runner, and the tab list says the tabs need the Mac unlocked.
@MainActor @Suite struct LockedSafariTests {
    // Validates: FR-430
    @Test func aStalledSafariIsToldInTimeWhileLocked() async {
        let stalled = StalledSafari()
        let b = SafariBrowser(scripts: stalled, lockedScripts: SilentSafari(), isLocked: { true })
        let own = OwnPages(cookies: { [] }, isLocked: { true })
        defer { own.closeAll() }
        let read = Dictionary(
            uniqueKeysWithValues: BrowserCapability.readTools(browser: b, own: own).map { ($0.tool.name, $0) })[
                "browser_look"]!
        let started = ContinuousClock.now
        let list = await read.handler(.object(["tabs": .bool(true)]))
        #expect(list.content.jsonText.contains("unlocks the Mac"), "\(list.content.jsonText)")
        let tab = await read.handler(.object(["tab": .string("10.2")]))
        #expect(tab.isError && tab.content.jsonText.contains("unlock"), "\(tab.content.jsonText)")
        // What matters is that the stalled runner is never asked; the time only has to fit the
        // relay's 30 s, as tests running side by side can keep this one waiting for seconds.
        #expect(stalled.calls.count == 0, "the stalled runner was used")
        #expect(ContinuousClock.now - started < .seconds(25))
    }
}

/// A Safari that never answers (a script waits until the call is cancelled).
struct StalledSafari: ScriptRunner {
    /// How many scripts it was asked to run.
    final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var count: Int { lock.withLock { n } }
        func add() { lock.withLock { n += 1 } }
    }
    let calls = Count()

    func run(_ script: String, _ args: [String]) async throws -> String {
        calls.add()
        try await Task.sleep(for: .seconds(3600))
        return ""
    }
}

/// A Safari that answers no script, as seen while the Mac is locked on 2026-11-01.
struct SilentSafari: ScriptRunner {
    func run(_ script: String, _ args: [String]) async throws -> String {
        throw ScriptError.timedOut(Unanswered(step: .script, after: .seconds(12)))
    }
}
