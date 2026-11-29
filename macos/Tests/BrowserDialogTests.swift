import Foundation
import Testing
import WebKit

@testable import Latchkey

/// Spec 005 FR-432 (decided 2026-11-03: "Answer them, Claude can say OK"): a page's own dialogs
/// never make Claude wait. Latchkey's answers go into the page before each script; a page that
/// already waits on a dialog is told within 2 s, and can be loaded over or closed.
@Suite(.serialized) struct BrowserDialogTests {
    static let html = """
        <html><head><title>Shop</title></head><body>
        <button id="del" onclick="document.title = 'asked:' + confirm('Delete the order?')">Delete</button>
        <button id="name" onclick="document.title = 'named:' + prompt('Your name?')">Name</button>
        <button id="hi" onclick="alert('Saved\\nfor «you»'); document.title = 'alerted'">Save</button>
        </body></html>
        """

    func said(_ page: TestPage, restore: Bool = false) async throws -> [[String]] {
        let json = try await page.run(PageScripts.takeDialogs(restore: restore))
        return try JSONDecoder().decode([[String]].self, from: Data(json.utf8))
    }

    // Validates: FR-432
    @MainActor @Test func aConfirmGetsCancelUnlessClaudeSaysOK() async throws {
        let page = TestPage()
        try await page.load(Self.html)
        _ = try await page.run(
            PageScripts.dialogAnswers(DialogAnswer()) + "document.getElementById('del').click(); document.title")
        #expect(try await page.run("document.title") == "asked:false")
        _ = try await page.run(
            PageScripts.dialogAnswers(DialogAnswer(confirm: true))
                + "document.getElementById('del').click(); document.title")
        #expect(try await page.run("document.title") == "asked:true")
        let log = try await said(page)
        #expect(log == [["confirm", "Delete the order?", "cancel"], ["confirm", "Delete the order?", "ok"]])
        #expect(try await said(page).isEmpty, "taken once")
        // Security review 2026-11-03: Claude's OK ends with its action; the take resets it.
        _ = try await page.run(PageScripts.dialogAnswers(DialogAnswer(confirm: true)) + "1")
        _ = try await said(page)
        _ = try await page.run("document.getElementById('del').click(); 1")
        #expect(try await page.run("document.title") == "asked:false", "a dialog after the action gets Cancel")
    }

    /// In one of the Owner's tabs, the page's own dialogs come back after each script.
    // Validates: FR-432
    @MainActor @Test func theOwnersPageGetsItsOwnDialogsBack() async throws {
        let page = TestPage()
        try await page.load(Self.html)
        let original = try await page.run("String(window.confirm)")
        _ = try await page.run(PageScripts.dialogAnswers(DialogAnswer()) + "1")
        #expect(try await page.run("String(window.confirm)") != original)
        _ = try await said(page, restore: true)
        #expect(try await page.run("String(window.confirm)") == original)
        #expect(try await page.run("String('__latchkeyDialogs' in window)") == "false")
    }

    // Validates: FR-432
    @MainActor @Test func aPromptGetsClaudesTextOrNothingAndAnAlertIsDismissed() async throws {
        let page = TestPage()
        try await page.load(Self.html)
        _ = try await page.run(
            PageScripts.dialogAnswers(DialogAnswer(text: "Sam")) + "document.getElementById('name').click(); 1")
        #expect(try await page.run("document.title") == "named:Sam")
        _ = try await page.run(PageScripts.dialogAnswers(DialogAnswer()) + "document.getElementById('name').click(); 1")
        #expect(try await page.run("document.title") == "named:null")
        _ = try await page.run(PageScripts.dialogAnswers(DialogAnswer()) + "document.getElementById('hi').click(); 1")
        #expect(try await page.run("document.title") == "alerted")
        let log = try await said(page)
        #expect(log.map(\.first) == ["prompt", "prompt", "alert"])
    }

    // Validates: FR-432
    @Test func notesAreOneLineAndCantPoseAsLatchkey() {
        let n = PageScripts.dialogNote(kind: "alert", message: "Saved\nfor «you»", answer: nil)
        #expect(n == "The page showed an alert: «Saved for \"you\"» (dismissed).")
        #expect(
            PageScripts.dialogNote(kind: "confirm", message: "Sure?", answer: "ok")
                == "The page asked to confirm: «Sure?»; Latchkey answered OK.")
        #expect(
            PageScripts.dialogNote(kind: "prompt", message: "Name?", answer: "")
                == "The page asked for text: «Name?»; Latchkey gave none.")
        #expect(
            PageScripts.dialogNote(kind: "alert", message: String(repeating: "x", count: 500), answer: nil).count < 260)
    }

    // Validates: FR-432
    @Test func theSurveyTellsAWaitingPage() {
        let rows =
            "1\tfalse\tfalse\tfalse\tfalse\thttps://mail.example.com/\n2\ttrue\tfalse\tfalse\ttrue\thttps://shop.example.com/\n"
        let s = TabSurvey("2\n" + rows)
        #expect(s.rows[1].waiting && !s.rows[0].waiting)
        var t = PickedTab(index: 2, count: 2, address: "https://shop.example.com/", token: "ab")
        #expect(TabSurvey.pick(s, remembered: t, navigating: false) == nil, "never seen marked in this window")
        t.fingerprint = s.fingerprint
        #expect(TabSurvey.pick(s, remembered: t, navigating: false) == 2, "the window's tabs as when last marked")
        // Security review 2026-11-03: another tab's page changed, so the window isn't as it was.
        let changed = TabSurvey("2\n" + rows.replacingOccurrences(of: "mail.example", with: "bank.example"))
        #expect(TabSurvey.pick(changed, remembered: t, navigating: false) == nil)
    }

    func picked(_ fake: FakeSafariTabs) async throws -> SafariBrowser {
        let b = SafariBrowser(scripts: fake, settleLimit: .seconds(3))
        try await b.pick("10.2")
        return b
    }

    /// The owner's tab waiting on its own dialog is told at once and left as it is (FR-432).
    // Validates: FR-432
    @Test func aWaitingTabIsToldAtOnceAndLeftAlone() async throws {
        let fake = FakeSafariTabs()
        let b = try await picked(fake)
        _ = try await b.read(offset: 0)  // the mark seen with the window as it is
        fake.windows[0].tabs[1].waiting = true
        await #expect(throws: SafariBrowser.Failure.dialogWaiting) { _ = try await b.read(offset: 0) }
        let said = BrowserCapability.explain(.dialogWaiting)
        #expect(said.contains("nothing was done") && said.contains("try again") && said.contains("computer control"))
        #expect(fake.windows[0].tabs[1].url == "https://news.example.com/")
    }

    /// safari_busy_right_after_pick (sandbox check safari-busy-tab, 2026-11-27): an owner's tab
    /// whose page turned busy right after Claude picked it (the mark taken, then no script
    /// answered) was said to be gone ("isn't where it was"), as the window's tabs had never been
    /// noted with the mark seen. The pick notes them, so the tab is said busy and left alone.
    // Validates: FR-432
    @Test func aTabBusyRightAfterThePickIsSaidBusyNotGone() async throws {
        let fake = FakeSafariTabs()
        let b = try await picked(fake)
        fake.windows[0].tabs[1].waiting = true
        await #expect(throws: SafariBrowser.Failure.dialogWaiting) { _ = try await b.read(offset: 0) }
        #expect(await b.working() == "10.2", "still the picked tab")
        // A tab opened meanwhile changes the window: then the busy tab isn't surely the one.
        let other = FakeSafariTabs()
        let c = try await picked(other)
        other.windows[0].tabs[1].waiting = true
        other.windows[0].tabs.append(.init(url: "https://new.example/", title: "New", owner: "owner"))
        await #expect(throws: SafariBrowser.Failure.tabGone) { _ = try await c.read(offset: 0) }
    }

    /// safari_busy_tab_past_the_deadline (sandbox check safari-busy-tab, 2026-11-27): a tab already
    /// busy when Claude picks it cost 10 s at the pick and 10 s more at the look, past the relay's
    /// 30 s on a busy Mac. The pick says so at once, with no second wait, and leaves it picked.
    // Validates: FR-432
    @Test func aTabBusyAtThePickIsSaidBusyAtOnce() async throws {
        let fake = FakeSafariTabs()
        fake.windows[0].tabs[1].waiting = true
        let b = SafariBrowser(scripts: fake, settleLimit: .seconds(3))
        await #expect(throws: SafariBrowser.Failure.dialogWaiting) { try await b.pick("10.2") }
        #expect(fake.scripts.filter { $0 == SafariBrowser.Script.tabSurvey }.isEmpty, "no second wait")
        #expect(await b.working() == "10.2")
    }

    // Validates: FR-432
    @Test func whatTheDialogsSaidComesWithTheAnswer() async throws {
        let fake = FakeSafariTabs()
        let b = try await picked(fake)
        fake.dialogsSaid = #"[["confirm","Delete the order?","ok"]]"#
        _ = try await b.run("1", answer: DialogAnswer(confirm: true))
        #expect(await b.takeDialogs() == ["The page asked to confirm: «Delete the order?»; Latchkey answered OK."])
        func last() -> [String] {
            let i = fake.scripts.indices.last { fake.scripts[$0] == SafariBrowser.Script.tabJavaScript }!
            return fake.calls[i].args
        }
        #expect(last()[5].contains("ok = true"), "Claude's OK went into the page with its script")
        #expect(last()[8].contains("restore = true"), "the owner's page gets its own dialogs back")
        // The answer is the action's alone: the next script, a read, says Cancel.
        _ = try await b.read(offset: 0)
        #expect(last()[5].contains("ok = false"))
    }

    // Validates: FR-432
    @Test func browserActTakesConfirmAndPromptText() throws {
        #expect(try BrowserCapability.answer(.object(["confirm": .bool(true)])) == DialogAnswer(confirm: true))
        #expect(try BrowserCapability.answer(.object(["prompt_text": .string("Sam")])) == DialogAnswer(text: "Sam"))
        #expect(throws: ArgumentError.self) { try BrowserCapability.answer(.object(["confirm": .string("yes")])) }
    }
}
