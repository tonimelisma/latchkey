import Foundation

/// A page of Claude's and the windows it opened (FR-446b). They can reach each other (a window knows
/// its opener), so what guards one guards all: the stop on plain HTTP after a sign-in was typed, a
/// dialog that holds the web process they share, sound, and how many there may be.
@MainActor final class WindowFamily {
    /// The most windows open besides the first page: a site can't fill Claude's pages with them.
    static let windowLimit = 2

    /// FR-421b: until when none of them may go to a plain-HTTP address.
    var plainHTTPRefusedUntil: ContinuousClock.Instant?

    private struct Member { weak var browser: LockedBrowser? }
    private var members: [Member] = []

    var browsers: [LockedBrowser] { members.compactMap(\.browser) }
    var hasRoom: Bool { browsers.count <= Self.windowLimit }

    func add(_ b: LockedBrowser) { members = members.filter { $0.browser != nil } + [Member(browser: b)] }
    func remove(_ b: LockedBrowser) { members.removeAll { $0.browser == nil || $0.browser === b } }
}
