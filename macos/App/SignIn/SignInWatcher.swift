import Foundation
import UserNotifications

/// Watches the import folder while the app runs, and tells the Owner how each import ended.
@MainActor
final class SignInWatcher {
    static let shared = SignInWatcher()

    /// The name of the last file taken in, for the one-touch export to know its file arrived.
    private(set) var lastTaken: String?
    /// Told after every import, with what the Owner was told.
    var imported: (SignInImport.Outcome) -> Void = { _ in }
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        try? SignInImport.prepare()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            Task { @MainActor in SignInWatcher.shared.tick() }
        }
        tick()
    }

    private func tick() {
        for outcome in SignInImport.check(taken: { self.lastTaken = $0 }) {
            EventLog.shared.record(
                .app, "Sign-in import: \(outcome)", error: { if case .imported = outcome { false } else { true } }())
            post(title: "Latchkey", body: outcome.told)
            imported(outcome)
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
