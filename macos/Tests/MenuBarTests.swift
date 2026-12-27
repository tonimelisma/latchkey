import AppKit
import Testing

@testable import Latchkey

/// `make ci` runs ten copies of the app side by side on the developer's own Mac.
@MainActor
struct MenuBarTests {
    // A test run puts nothing in the developer's menu bar.
    @Test func aTestRunHasNoMenuBarIcon() {
        let icons = NSApp.windows.filter { $0.className.contains("StatusBar") }
        #expect(icons.isEmpty, "\(NSApp.windows.map(\.className))")
    }
}
