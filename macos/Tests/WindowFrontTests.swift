import AppKit
import Testing

@testable import Latchkey

/// Showing a window from the menu, with a stand-in app and window: nothing appears on the screen.
@MainActor
struct WindowFrontTests {
    final class App: WindowFront {
        var ordinaryWindows: [NSWindow] = []
        var did: [String] = []
        func becomeRegular() { did.append("regular") }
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
}
