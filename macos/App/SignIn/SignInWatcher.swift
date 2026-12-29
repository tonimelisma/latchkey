import Foundation
import UserNotifications

/// Watches the import folder while the app runs, and tells the Owner how each import ended.
@MainActor
final class SignInWatcher {
    static let shared = SignInWatcher()

    /// The name of the last file taken in, for the one-touch export to know its file arrived.
    private(set) var lastTaken: String?
    /// Told after every import, with what the Owner was told.
    var imported: (SignInImport.Taken) -> Void = { _ in }
    private var timer: Timer?
    /// The files taken in that couldn't be deleted, kept over a restart: an old file is never
    /// taken in over newer passwords.
    private static let undeletedKey = "signInUndeletedFiles"

    func start() {
        guard timer == nil else { return }
        try? SignInImport.prepare()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            Task { @MainActor in SignInWatcher.shared.tick() }
        }
        tick()
    }

    private func tick() {
        let before = Set(UserDefaults.standard.stringArray(forKey: Self.undeletedKey) ?? [])
        var undeleted = before
        let all = SignInImport.check(stuck: &undeleted) { lastTaken = $0 }
        if undeleted != before {
            UserDefaults.standard.set(undeleted.sorted(), forKey: Self.undeletedKey)
            EventLog.shared.record(.app, "Sign-in import: files that couldn't be deleted yet: \(undeleted.count)")
        }
        for one in all {
            let worked = if case .imported = one.outcome { one.deleted } else { false }
            EventLog.shared.record(
                .app, "Sign-in import: \(one.outcome), the file \(one.deleted ? "is gone" : "couldn't be deleted")",
                error: !worked)
            SignInImport.remember(one.outcome)
            post(title: one.title, body: one.told)
            imported(one)
        }
    }

    func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // Asked in setup, never here (FR-623).
        Task {
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
