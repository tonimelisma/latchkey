import Foundation

/// The steps one call took, with their times (spec 005 FR-492): kept in the call's activity entry
/// and sent with it in a problem report's machine part, so a slow or cut-off call says where its
/// time went (owner-tab clicks took 15–23 s on 2026-11-28 with nothing saying why). Step names are
/// Latchkey's own fixed words, never a page's text, an address, or anything Claude typed.
final class CallSteps: @unchecked Sendable {
    struct Step: Codable, Sendable, Equatable {
        var name: String
        /// Milliseconds from the call's start to the step's.
        var at: Int
        /// How long it took; nil while it still runs (it was running when the call was answered).
        var ms: Int?
        /// 0 for a step of the call itself, 1 for a step inside one, and so on.
        var depth: Int
        /// The step may carry out Claude's action (the script that clicks, a tab opened): after
        /// it started, the action may have happened even if the call didn't finish.
        var acts: Bool?
        /// nil when it ended normally; else "error", "timed out" or "cancelled".
        var outcome: String?
    }

    /// The call's steps, while it runs: set by the app around each call (AppModel), and by tests.
    @TaskLocal static var current: CallSteps?
    @TaskLocal private static var depth = 0
    /// Inside a step that stands for its own inner steps (a wait that polls the page): those
    /// aren't listed one by one.
    @TaskLocal private static var folded = false

    /// At most this many steps are kept; the rest are counted.
    static let maxSteps = 60

    private let lock = NSLock()
    private let start = ContinuousClock.now
    private var steps: [Step] = []
    private var left = 0
    /// Kept apart from the list, so an acting step still counts when the list is full or the step
    /// runs inside a folded one (security review 2026-11-29).
    private var acted = false

    var list: [Step] { lock.withLock { steps } }
    /// Steps not kept because the list was full.
    var leftOut: Int { lock.withLock { left } }

    /// The time since the call began.
    var elapsed: Duration { ContinuousClock.now - start }

    /// The steps still running, outermost first (each inside the one before), and how long each
    /// has run.
    func running() -> [(step: Step, for: Duration)] {
        lock.withLock {
            let now = ContinuousClock.now - start
            return steps.filter { $0.ms == nil }.map { ($0, now - .milliseconds($0.at)) }
        }
    }

    /// Whether a step that may carry out Claude's action has started.
    var actionStarted: Bool { lock.withLock { acted } }

    private func noteActing() { lock.withLock { acted = true } }

    private func begin(_ name: String, acts: Bool) -> Int? {
        lock.withLock {
            if acts { acted = true }
            guard steps.count < Self.maxSteps else {
                left += 1
                return nil
            }
            steps.append(
                Step(
                    name: name, at: Self.ms(ContinuousClock.now - start), ms: nil, depth: Self.depth,
                    acts: acts ? true : nil))
            return steps.count - 1
        }
    }

    private func end(_ i: Int?, began: ContinuousClock.Instant, outcome: String?) {
        guard let i else { return }
        lock.withLock {
            steps[i].ms = Self.ms(ContinuousClock.now - began)
            steps[i].outcome = outcome
        }
    }

    static func ms(_ d: Duration) -> Int {
        let c = d.components
        return Int(c.seconds) * 1000 + Int(c.attoseconds / 1_000_000_000_000_000)
    }

    /// What an error means for a step's outcome; never its text, which may be a page's.
    static func outcome(_ error: Error) -> String {
        if error is CancellationError || Task.isCancelled { return "cancelled" }
        if case ScriptError.timedOut = error { return "timed out" }
        return "error"
    }

    /// Runs `body` as one step of the call being answered (none: just runs it). `acts`: the step
    /// may carry out Claude's action. `folded`: steps inside it aren't listed one by one.
    static func step<T>(
        _ name: String, acts: Bool = false, folded fold: Bool = false,
        isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> T
    ) async throws -> T {
        guard let steps = current else { return try await body() }
        if folded {
            if acts { steps.noteActing() }
            return try await body()
        }
        let began = ContinuousClock.now
        let i = steps.begin(name, acts: acts)
        do {
            let value = try await $depth.withValue(depth + 1) {
                try await $folded.withValue(fold) { try await body() }
            }
            steps.end(i, began: began, outcome: Task.isCancelled ? "cancelled" : nil)
            return value
        } catch {
            steps.end(i, began: began, outcome: outcome(error))
            throw error
        }
    }

    /// The same, for work that can't fail.
    static func step<T>(
        _ name: String, acts: Bool = false, folded fold: Bool = false,
        isolation: isolated (any Actor)? = #isolation, _ body: () async -> T
    ) async -> T {
        guard let steps = current else { return await body() }
        if folded {
            if acts { steps.noteActing() }
            return await body()
        }
        let began = ContinuousClock.now
        let i = steps.begin(name, acts: acts)
        let value = await $depth.withValue(depth + 1) { await $folded.withValue(fold) { await body() } }
        steps.end(i, began: began, outcome: Task.isCancelled ? "cancelled" : nil)
        return value
    }

    /// One line for Latchkey's log: each step with its time, inner steps after "›".
    func summary() -> String {
        let all = list
        var parts = all.map { s -> String in
            let time = s.ms.map { Self.seconds(.milliseconds($0)) } ?? "still running"
            let mark = String(repeating: "›", count: s.depth)
            return "\(mark)\(mark.isEmpty ? "" : " ")\(s.name) \(time)\(s.outcome.map { " (\($0))" } ?? "")"
        }
        let more = leftOut
        if more > 0 { parts.append("\(more) more steps") }
        return parts.isEmpty ? "no steps" : parts.joined(separator: "; ")
    }

    /// "1.2 s".
    static func seconds(_ d: Duration) -> String {
        String(format: "%.1f s", Double(ms(d)) / 1000)
    }

    /// "1.2 seconds", for Claude's answers.
    static func secondsWords(_ d: Duration) -> String {
        String(format: "%.1f seconds", Double(ms(d)) / 1000)
    }
}
