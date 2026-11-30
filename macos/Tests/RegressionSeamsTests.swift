import ApplicationServices
import Foundation
import Testing

@testable import Latchkey

/// Regression cases whose live check needs macOS's privacy system or another app's window, tested
/// at the decision Latchkey's own code makes (docs/regression-coverage.md).
@Suite struct RegressionSeamsTests {
    // MARK: regressions.never_disturb_no_permission_prompts

    /// 2026-10-31: a script for an app macOS hadn't asked about raised "Allow Latchkey to …" on
    /// the owner's screen during use. Such a script is refused before osascript runs (FR-623).
    // Validates: FR-623
    @Test func aScriptForAnAppMacOSHasntAskedAboutIsNeverRun() async {
        let runner = OSAScriptRunner(app: "com.apple.Notes", automation: { _ in .notAsked }, checks: AutomationChecks())
        await #expect(throws: ScriptError.notAllowed) {
            _ = try await runner.run("return \"ran\"", [])
        }
    }

    // MARK: regressions.setup_ask_now_says_what_is_off

    /// decided 2026-11-21: Ask Now did nothing when Mail had been turned off for Latchkey earlier,
    /// which macOS never asks about again. Setup's note names the apps and where to turn them on.
    @Test func appsTurnedOffEarlierAreNamedWithWhereToTurnThemOn() throws {
        #expect(AppModel.turnedOffNote([]) == nil)
        let one = try #require(AppModel.turnedOffNote(["Mail"]))
        #expect(one.hasPrefix("Mail was turned off for Latchkey earlier, so macOS won't ask again."), "\(one)")
        #expect(one.contains("Privacy & Security → Automation") && one.hasSuffix("turn on Mail."), "\(one)")
        let two = try #require(AppModel.turnedOffNote(["Mail", "Notes"]))
        #expect(two.hasPrefix("Mail, Notes were turned off"), "\(two)")
        #expect(two.hasSuffix("turn on Mail and Notes."), "\(two)")
    }

    /// Issue #28 (sandbox check setup-names-what-is-off, on the image that starts each app once):
    /// macOS answers whether Latchkey may control an app only while that app runs. Mail had been
    /// allowed while it ran once, so Latchkey remembered "allowed"; with Mail turned off and quit,
    /// Ask Now never asked macOS again and said nothing was off. Ask Now now asks again, opening
    /// the app hidden, for every app macOS couldn't answer for whose remembered state isn't
    /// "never asked" (those are asked anyway).
    // Validates: FR-623a
    @Test func askNowAsksAgainForAClosedAppItRememberedAsAllowed() {
        let mail = Permissions.mailApp, notes = Permissions.notesApp, safari = Permissions.safariApp
        let again = AppModel.askAgainOpening(
            unanswered: [mail, notes], remembered: [mail: .allowed, notes: .notAsked, safari: .allowed])
        #expect(again == [mail])
        #expect(AppModel.askAgainOpening(unanswered: [mail], remembered: [mail: .denied]) == [mail])
        #expect(AppModel.askAgainOpening(unanswered: [], remembered: [mail: .allowed]).isEmpty)
    }

    // MARK: regressions.computer_window_buttons_named

    /// 2026-11-20: a window's close, minimize and zoom buttons were listed with empty names, so
    /// the close button had to be guessed. Their kind names them.
    // Validates: FR-516
    @Test func windowButtonsWithoutATitleAreNamedByTheirKind() {
        for sub in ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"] {
            let name = AppWindowReader.label(
                title: nil, description: "", help: nil, subrole: sub, roleDescription: { "close button" })
            #expect(name == "close button", "\(sub)")
        }
        // A title wins; other untitled elements stay unnamed rather than get their kind.
        #expect(
            AppWindowReader.label(
                title: "Save", description: "d", help: nil, subrole: "AXCloseButton", roleDescription: { "button" })
                == "Save")
        #expect(
            AppWindowReader.label(
                title: "", description: "Search", help: nil, subrole: nil, roleDescription: { "text field" })
                == "Search")
        #expect(
            AppWindowReader.label(title: nil, description: nil, help: nil, subrole: nil, roleDescription: { "group" })
                == "")
    }

    // MARK: regressions.computer_press_selects_sidebar_row

    /// 2026-11-20/22: press couldn't select a SwiftUI sidebar row (Otos). A press on a row, a
    /// cell, or text in one selects the row; a button or checkbox in a row is pressed instead.
    // Validates: FR-515
    @Test func aPressOnARowItsCellOrItsTextSelectsTheRow() {
        for role in ["AXRow", "AXCell", "AXStaticText"] { #expect(AppWindowReader.selectsRow(role: role), "\(role)") }
        for role in ["AXButton", "AXCheckBox", "AXTextField", "AXPopUpButton", "AXLink"] {
            #expect(!AppWindowReader.selectsRow(role: role), "\(role)")
        }
    }

    // MARK: regressions.computer_press_opens_finder_sidebar_row

    /// Issue #5 (decided 2026-11-29, ADR 0202): a press on a row of Finder's sidebar selected it,
    /// but Finder opens a folder only on a click, so its window kept showing the old folder. After
    /// selecting a row of Finder's sidebar, the press opens it; a row of Finder's file list, or of
    /// another app's sidebar, is only selected.
    // Validates: FR-517
    @Test func aPressOnARowOfFindersSidebarAlsoOpensIt() {
        // As read from Finder on macOS 26 and 27: the sidebar's outline, its scroll area, the
        // window's split group, the window.
        let sidebar = ["AXOutline", "AXScrollArea", "AXSplitGroup", "AXWindow"]
        #expect(AppWindowReader.opensAfterSelecting(app: "com.apple.finder", rowAncestry: sidebar))
        // Finder's list view is an outline one split group further in: its rows are files.
        let listView = ["AXOutline", "AXScrollArea", "AXSplitGroup", "AXSplitGroup", "AXWindow"]
        #expect(!AppWindowReader.opensAfterSelecting(app: "com.apple.finder", rowAncestry: listView))
        #expect(!AppWindowReader.opensAfterSelecting(app: "com.apple.mail", rowAncestry: sidebar))
        #expect(!AppWindowReader.opensAfterSelecting(app: nil, rowAncestry: sidebar))
    }

    /// Sandbox check `computer-sidebar-row`, 2026-11-29: Finder opened Downloads on the cell's
    /// `AXOpen` but answered "attribute unsupported" (-25205), so the press said it didn't open
    /// while the window showed Downloads; without the `AXOpen` the window stayed on Documents.
    // Validates: FR-517
    @Test func findersAttributeUnsupportedAnswerToItsOpenIsAnOpen() {
        #expect(AppWindowReader.openOutcome(.success) == .opened)
        #expect(AppWindowReader.openOutcome(.attributeUnsupported) == .opened)
        #expect(AppWindowReader.openOutcome(.actionUnsupported) == .notOpened(AXError.actionUnsupported.rawValue))
        #expect(AppWindowReader.openOutcome(.cannotComplete) == .notOpened(AXError.cannotComplete.rawValue))
        #expect(AppWindowReader.openOutcome(.invalidUIElement) == .notOpened(AXError.invalidUIElement.rawValue))
    }
}
