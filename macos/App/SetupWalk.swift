import Foundation

/// The walk through System Settings' switches (FR-623), remembered across a restart (FR-623b):
/// macOS quits and reopens the app to apply Full Disk Access and Screen Recording while the Owner
/// is in the middle of it, and the app that comes back goes on where the walk was.
struct SetupWalk {
    static let key = "setupWalkPageOpened"
    /// How long after its last page a start still belongs to the walk. Long enough to find a switch
    /// and answer "Quit & Reopen"; short enough that a start at the next login opens no page.
    static let lasts: TimeInterval = 10 * 60

    let defaults: UserDefaults

    /// A page was opened for the Owner.
    func opened(now: Date = Date()) { defaults.set(now, forKey: Self.key) }

    /// Every switch is on, or the Owner put setup off.
    func ended() { defaults.removeObject(forKey: Self.key) }

    func inProgress(now: Date = Date()) -> Bool {
        guard let at = defaults.object(forKey: Self.key) as? Date else { return false }
        return (0..<Self.lasts).contains(now.timeIntervalSince(at))
    }
}

/// What a start does about setup (FR-078, FR-621, FR-623b).
enum SetupStart: Equatable {
    /// Not paired: the setup window, at once.
    case connect
    /// The Owner was walking the switches when macOS restarted the app: the window and the next
    /// page, at once.
    case goOn
    /// Paired: the window only for steps macOS says are missing, once it has said (FR-621).
    case whenSettled

    static func decide(paired: Bool, walking: Bool) -> SetupStart {
        guard paired else { return .connect }
        return walking ? .goOn : .whenSettled
    }
}

/// Start at Login belongs to the installed app alone (FR-076a). A development build that set it
/// started at the next login beside the installed app, from Xcode's build folder, unpaired and
/// with none of its permissions, and looked like the installed app with everything lost
/// (2026-12-19).
enum LoginItem {
    enum Change: Equatable { case register, unregister }

    /// What a start changes: the installed app registers once, at its first launch (FR-076); a
    /// development build removes a login item an earlier one left.
    static func atStart(identity: AppIdentity = .current, launchedBefore: Bool, registered: Bool) -> Change? {
        guard offered(identity: identity) else { return registered ? .unregister : nil }
        return launchedBefore ? nil : .register
    }

    /// Whether Settings offers Start at Login.
    static func offered(identity: AppIdentity = .current) -> Bool { identity == .release }
}
