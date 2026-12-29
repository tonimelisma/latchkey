import Foundation

/// Spec 005 FR-491 (Constitution II, ADR 0004): every browser call answers before the relay's
/// 30 s, and says what was running when it couldn't finish. FR-492: a slow or cut-off call's steps
/// go to Latchkey's log, where latchkey_log and a problem report find them.
extension BrowserCapability {
    enum CallLimit {
        /// The relay gives a browser call 30 s from when it sends it; 3 s are left for the answer's
        /// way back and the relay's own work.
        static let limit: Duration = .seconds(27)
        /// The clock the limit is measured on (tests move one by hand, spec 016 FR-1602).
        @TaskLocal static var clock: any Clock<Duration> = ContinuousClock()
        /// How long after a call's arrival its script goes on as a task, for an app that takes tasks
        /// (FR-463d): early enough to ask the page whether it still answers. Tests shorten it.
        @TaskLocal static var goesOn: Duration = .seconds(20)
        /// A call that took longer than this has its steps logged (FR-492).
        static let slow: Duration = .seconds(5)
    }

    /// What a call is, for its answer at the limit and its log line: the tool, the action Claude
    /// named (browser_act), and the page browser_look opened, if it did.
    struct CallKind: Sendable {
        var tool: String
        var action: String?
        var opened: OpenedName?

        var label: String { action.map { "\(tool) \($0)" } ?? tool }
    }

    /// Runs one browser call within `CallLimit.limit`. At the limit the call is cancelled (its
    /// script stopped) and answered with the step that was running and whether Claude's action
    /// may have run; a late result is dropped, and logged with its steps.
    static func bounded(_ kind: CallKind, _ body: @escaping @Sendable () async -> ToolResult) async -> ToolResult {
        let steps = CallSteps.current ?? CallSteps()
        let ended = Ended()
        let clock = CallLimit.clock
        // Counted from the call's arrival (its steps' clock), not from here.
        let limit = max(CallLimit.limit - steps.elapsed, .seconds(1))
        // Read at the moment the call stops waiting, before its work is cancelled: work that ends
        // when cancelled ends its steps, and the answer names the step that was running.
        let atLimit = AtLimit()
        let result = await CallSteps.$current.withValue(steps) {
            await Deadline.first(
                within: limit, clock: clock,
                givingUp: {
                    ended.markLate()
                    // Closed to acting steps before the answer is made: what it says stays true.
                    atLimit.set(acted: steps.closeActing(), running: steps.running())
                }
            ) {
                let r = await body()
                if ended.late {
                    EventLog.shared.record(
                        .browser,
                        "\(kind.label) ended \(CallSteps.seconds(steps.elapsed)) after it began, after Latchkey had answered it at its limit; its result was dropped. Steps: \(steps.summary())"
                    )
                }
                return r
            }
        }
        if let result {
            if steps.elapsed > CallLimit.slow {
                EventLog.shared.record(
                    .browser,
                    "\(kind.label) took \(CallSteps.seconds(steps.elapsed))\(result.isError ? " and failed" : ""). Steps: \(steps.summary())"
                )
            }
            return result
        }
        // Never without the hook today; if it were, read now (an acting step is still refused).
        let taken = atLimit.value
        let acted = taken?.acted ?? steps.closeActing()
        let running = taken?.running ?? steps.running()
        let cancelled = Task.isCancelled
        EventLog.shared.record(
            .browser,
            "\(kind.label) \(cancelled ? "was cancelled" : "reached its limit") after \(CallSteps.seconds(steps.elapsed)). Steps: \(steps.summary())",
            error: true)
        return .text(late(kind, running: running, acted: acted, cancelled: cancelled), isError: true)
    }

    /// FR-491: what Claude is told when a call didn't finish by its limit.
    static func late(
        _ kind: CallKind, running: [(step: CallSteps.Step, for: Duration)], acted: Bool, cancelled: Bool
    ) -> String {
        let why =
            cancelled
            ? "Latchkey stopped this call before it finished (it was cancelled)"
            : "Latchkey stopped this call after \(Int(CallLimit.limit.components.seconds)) seconds, so that you get an answer before the relay's limit"
        var what = ""
        if let outer = running.first {
            let inner = running.dropFirst().map { "\($0.step.name) for \(CallSteps.seconds($0.for))" }
            what =
                " while \(outer.step.name) was still running (for \(CallSteps.seconds(outer.for))"
                + (inner.isEmpty ? "" : "; in it, " + inner.joined(separator: ", ")) + ")"
        }
        var then: String
        if kind.tool == "browser_act" {
            let action = kind.action ?? "action"
            then =
                acted
                ? "The \(action) may already have happened: read the page with browser_look before doing it again."
                : "The \(action) hadn't started, so nothing was done to the page."
        } else if let name = kind.opened?.name {
            then =
                "Your page \"\(name)\" is open and may still be loading: read it with browser_look and page \"\(name)\"."
        } else if acted {
            then = "A page may have been opened or moved: list them with browser_look and tabs."
        } else {
            then = "Nothing was changed."
        }
        return "\(why)\(what). \(then)"
    }

    /// What the call's steps were when it stopped waiting.
    private final class AtLimit: @unchecked Sendable {
        private let lock = NSLock()
        private var taken: (acted: Bool, running: [(step: CallSteps.Step, for: Duration)])?
        func set(acted: Bool, running: [(step: CallSteps.Step, for: Duration)]) {
            lock.withLock { taken = (acted: acted, running: running) }
        }
        var value: (acted: Bool, running: [(step: CallSteps.Step, for: Duration)])? { lock.withLock { taken } }
    }

    /// Whether the call was already answered at its limit when its work ended.
    private final class Ended: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var late: Bool { lock.withLock { value } }
        func markLate() { lock.withLock { value = true } }
    }
}
