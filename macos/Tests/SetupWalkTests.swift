import Foundation
import Testing

@testable import Latchkey

/// Setup goes on by itself after macOS's "Quit & Reopen" (FR-623b), a development build never
/// starts itself at login (FR-076a), and it says which build it is (FR-076b). Found 2026-12-19: a
/// leftover Debug build started at login beside the installed app, looked exactly like it, and its
/// setup had to be picked up again from the menu after each restart macOS asked for.
@Suite struct SetupWalkTests {
    private func walk() throws -> (SetupWalk, UserDefaults) {
        let name = "SetupWalkTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return (SetupWalk(defaults: defaults), defaults)
    }

    // Validates: FR-623b
    @Test func aWalkIsRememberedForTenMinutesAfterItsLastPage() throws {
        let (walk, _) = try walk()
        let opened = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(!walk.inProgress(now: opened), "nothing was opened")
        walk.opened(now: opened)
        #expect(walk.inProgress(now: opened.addingTimeInterval(11)), "the restart macOS asked for")
        #expect(walk.inProgress(now: opened.addingTimeInterval(9 * 60)))
        #expect(!walk.inProgress(now: opened.addingTimeInterval(10 * 60)), "a start much later is not that restart")
        #expect(!walk.inProgress(now: opened.addingTimeInterval(-60)), "the clock went back")
    }

    // Validates: FR-623b
    @Test func aFinishedOrStoppedWalkIsForgotten() throws {
        let (walk, _) = try walk()
        let opened = Date(timeIntervalSince1970: 1_800_000_000)
        walk.opened(now: opened)
        walk.ended()
        #expect(!walk.inProgress(now: opened.addingTimeInterval(11)))
    }

    /// Another copy of the walk (the app after its restart) reads what the first one wrote.
    // Validates: FR-623b
    @Test func theWalkIsReadFromStorage() throws {
        let (walk, defaults) = try walk()
        let opened = Date(timeIntervalSince1970: 1_800_000_000)
        walk.opened(now: opened)
        #expect(SetupWalk(defaults: defaults).inProgress(now: opened.addingTimeInterval(11)))
    }

    // Validates: FR-623b
    @Test func aStartInTheMiddleOfTheWalkGoesOnWithIt() {
        #expect(SetupStart.decide(paired: false, walking: false) == .connect)
        #expect(SetupStart.decide(paired: false, walking: true) == .connect, "nothing to walk before pairing")
        #expect(SetupStart.decide(paired: true, walking: true) == .goOn)
        #expect(SetupStart.decide(paired: true, walking: false) == .whenSettled)
    }

    // Validates: FR-076a
    @Test func onlyTheInstalledAppStartsItselfAtLogin() {
        #expect(LoginItem.atStart(identity: .release, launchedBefore: false, registered: false) == .register)
        #expect(LoginItem.atStart(identity: .release, launchedBefore: true, registered: false) == nil, "turned off")
        #expect(LoginItem.atStart(identity: .release, launchedBefore: true, registered: true) == nil)
        #expect(LoginItem.atStart(identity: .development, launchedBefore: false, registered: false) == nil)
        #expect(
            LoginItem.atStart(identity: .development, launchedBefore: true, registered: true) == .unregister,
            "a login item an earlier development build left")
        #expect(!LoginItem.offered(identity: .development))
        #expect(LoginItem.offered(identity: .release))
    }

    // Validates: FR-076b
    @Test func aDevelopmentBuildSaysSo() throws {
        #expect(AppIdentity.release.name == "Latchkey")
        #expect(AppIdentity.development.name == "Latchkey Dev")
        // The same names macOS shows (project.yml's LATCHKEY_DISPLAY_NAME).
        let text = try String(contentsOf: IdentityTests.macos.appending(path: "project.yml"), encoding: .utf8)
        #expect(text.contains("      LATCHKEY_DISPLAY_NAME: \(AppIdentity.release.name)\n"))
        #expect(text.contains("      LATCHKEY_DISPLAY_NAME: \(AppIdentity.development.name)\n"))
    }

    /// The General tab showed the version twice (2026-12-19).
    @Test func settingsShowTheVersionOnce() throws {
        let views = try String(contentsOf: IdentityTests.macos.appending(path: "App/Views.swift"), encoding: .utf8)
        #expect(views.components(separatedBy: #"LabeledContent("Version""#).count - 1 == 1)
    }
}
