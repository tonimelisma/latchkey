import Foundation

/// macOS's Automation check (`AEDeterminePermissionToAutomateTarget`), one at a time per app
/// (FR-493; ADR 0210). The check waits on the app itself, and can't be interrupted: with the lid
/// closed and no display on, Safari's main thread stopped for minutes (2026-11-29), every call
/// waited the check's whole limit, and each left a thread blocked inside it. Now a call while a
/// check is in flight shares that check, and once the check has gone past the limit, a call
/// answers at once with how long it has gone unanswered. The check that finally answers ends the
/// wait, and Latchkey's log says after how long.
final class AutomationChecks: @unchecked Sendable {
    static let shared = AutomationChecks()

    enum Answer: Sendable {
        case answered(Permissions.Automation?)
        /// `after`: how long the check has gone unanswered; `earlier`: it was asked for an earlier
        /// call.
        case unanswered(after: Duration, earlier: Bool)
    }

    private struct Asked {
        var id: UUID
        var since: ContinuousClock.Instant
        var answer: Task<Permissions.Automation?, Never>
    }

    private let lock = NSLock()
    private var asked: [String: Asked] = [:]

    /// Whether a check for `app` is in flight.
    func isWaiting(on app: String) -> Bool { lock.withLock { asked[app] != nil } }

    /// The answer of the check for `app`, waiting at most until the check is `limit` old.
    func check(
        _ app: String, within limit: Duration,
        _ automation: @escaping @Sendable (String) async -> Permissions.Automation?
    ) async -> Answer {
        let now = ContinuousClock.now
        let (current, earlier) = lock.withLock { () -> (Asked, Bool) in
            if let a = asked[app] { return (a, true) }
            let id = UUID()
            // The check clears itself before it answers, so no call finds an answered check still
            // waiting (security review 2026-11-29).
            let a = Asked(
                id: id, since: now,
                answer: Task.detached { [self] in
                    let answer = await automation(app)
                    finished(app, id: id, since: now)
                    return answer
                })
            asked[app] = a
            return (a, false)
        }
        let age = now - current.since
        if age >= limit { return .unanswered(after: age, earlier: true) }
        let answer = await Deadline.first(within: limit - age) { () async -> Permissions.Automation?? in
            .some(await current.answer.value)
        }
        guard let answer else { return .unanswered(after: ContinuousClock.now - current.since, earlier: earlier) }
        return .answered(answer)
    }

    /// Ends the wait once the check answers; says how long it took when that was past 3 s.
    private func finished(_ app: String, id: UUID, since: ContinuousClock.Instant) {
        let took = ContinuousClock.now - since
        lock.withLock {
            if asked[app]?.id == id { asked[app] = nil }
        }
        if took > .seconds(3) {
            EventLog.shared.record(
                .permissions, "The Automation check for \(app) answered after \(CallSteps.seconds(took))")
        }
    }
}
