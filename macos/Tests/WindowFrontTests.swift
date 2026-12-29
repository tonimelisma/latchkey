import AppKit
import Testing

@testable import Latchkey

/// Showing a window from the menu, with a stand-in app and window: nothing appears on the screen.
@MainActor
struct WindowFrontTests {
    final class App: WindowFront {
        var ordinaryWindows: [NSWindow] = []
        var did: [String] = []
        var isRegular = false
        func becomeRegular() {
            isRegular = true
            did.append("regular")
        }
        func becomeMenuBarOnly() {
            isRegular = false
            did.append("menu bar only")
        }
        func activate() { did.append("activate") }
    }

    final class StandInWindow: NSWindow {
        var ordered: () -> Void = {}
        override func orderFrontRegardless() { ordered() }
    }

    private func window(_ name: String, in app: App) -> StandInWindow {
        let w = StandInWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        w.ordered = { [weak app] in app?.did.append("front " + name) }
        return w
    }

    /// The Activity window opened behind the app in front: Latchkey asked to be activated while it
    /// lived only in the menu bar, which macOS refused (2026-12-10).
    /// Validates: FR-616a
    @Test func aWindowChosenInTheMenuOpensInFront() {
        let app = App()
        app.ordinaryWindows = [window("settings", in: app)]
        app.showInFront {
            app.did.append("open")
            app.ordinaryWindows.append(window("activity", in: app))
        }
        #expect(app.did == ["regular", "activate", "open", "front activity"])
    }

    /// The window that offers an update opened behind the app in front: Latchkey left the Dock, and
    /// with that stopped being the active app, between it and the progress window before it.
    /// fixtures/issues/update-window-opened-behind
    /// Validates: FR-616b
    @Test func latchkeyStaysInTheDockBetweenTheWindowsOfACheckForUpdates() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../fixtures/issues/update-window-opened-behind/windows.txt").standardizedFileURL
        let steps = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(steps.count > 2)

        let app = App()
        let center = NotificationCenter()
        let presence = WindowPresence(app: app, center: center)
        presence.checkingForUpdates = true
        for step in steps {
            let name = String(step.drop { $0 != " " }.dropFirst())
            if step.hasPrefix("open ") {
                let opened = window(name, in: app)
                opened.title = name
                app.ordinaryWindows.append(opened)
                center.post(name: NSWindow.didBecomeKeyNotification, object: opened)
            } else {
                let closed = try #require(app.ordinaryWindows.first { $0.title == name })
                center.post(name: NSWindow.willCloseNotification, object: closed)
                app.ordinaryWindows.removeAll { $0 === closed }
            }
            #expect(app.isRegular, "after: \(step)")
        }
        #expect(!app.did.contains("menu bar only"))

        // Once Sparkle is done, no window is left and Latchkey is in the menu bar only again.
        presence.checkingForUpdates = false
        #expect(!app.isRegular)
    }

    /// Outside such a check, the last window that closes still takes Latchkey out of the Dock.
    /// Validates: FR-616b
    @Test func theLastWindowThatClosesTakesLatchkeyOutOfTheDock() {
        let app = App()
        let center = NotificationCenter()
        let presence = WindowPresence(app: app, center: center)
        let settings = window("settings", in: app)
        app.ordinaryWindows = [settings]
        center.post(name: NSWindow.didBecomeKeyNotification, object: settings)
        #expect(app.isRegular)
        center.post(name: NSWindow.willCloseNotification, object: settings)
        #expect(!app.isRegular)
        withExtendedLifetime(presence) {}
    }
}
