import Foundation

/// Runs AppleScript to drive other apps (spec 002). A protocol so tests can stand in.
protocol ScriptRunner: Sendable {
    /// Runs `script`, whose `on run argv` handler receives `args`; returns what it returns.
    func run(_ script: String, _ args: [String]) async throws -> String
}

enum ScriptError: Error, Equatable {
    /// A step didn't answer in time (spec 005 FR-490): which one, and how long Latchkey waited.
    case timedOut(Unanswered)
    /// The Owner hasn't allowed Latchkey to control the app (Automation, error -1743).
    case notAllowed
    case failed(String)
}

/// The step of a script that didn't answer in time, and how long Latchkey had waited for it.
struct Unanswered: Equatable, Sendable {
    enum Step: Sendable, Equatable {
        /// macOS's Automation check (AEDeterminePermissionToAutomateTarget): the script never ran.
        case automationCheck
        /// The script ran past its limit and was stopped.
        case script
        /// The app didn't answer one of the script's Apple Events in time (AppleScript error -1712).
        case appleEvent
    }

    var step: Step
    var after: Duration
    /// The Automation check was asked for an earlier call and still hadn't answered (FR-493).
    var earlier = false
    /// The Mac's lid was closed when the step didn't answer (FR-494).
    var lidClosed = false

    /// Whether any of the script reached the app.
    var scriptRan: Bool { step != .automationCheck }

    /// "25.0 seconds".
    var waited: String { CallSteps.secondsWords(after) }

    /// What macOS's Automation check did: "didn't answer within 25.0 seconds", or, for a check an
    /// earlier call asked (FR-493), "hasn't answered for 62.0 seconds".
    var checkWords: String { earlier ? "hasn't answered for \(waited)" : "didn't answer within \(waited)" }
}

/// Runs scripts in `osascript`, so a stuck app can be abandoned at the deadline (an in-process
/// NSAppleScript can't be stopped and must stay on the main thread). The user's text travels as
/// arguments, never inside the script, after "--" so that none of it is read as an option (an
/// argument "-e" would otherwise add a line of AppleScript; security scan 2026-10-24).
struct OSAScriptRunner: ScriptRunner {
    /// The app the scripts control; when macOS hasn't asked about it yet, a script would raise
    /// its question during use, so it isn't run (FR-623).
    var app: String?
    var timeout: Duration = .seconds(25)
    /// macOS's Automation answer for `app` (a stand-in in tests).
    var automation: @Sendable (String) async -> Permissions.Automation? = { await Permissions.automationOpening($0) }
    /// One Automation check at a time per app (FR-493); tests pass their own.
    var checks: AutomationChecks = .shared
    /// The Mac's state, said when the app doesn't answer (FR-494), and with each answer while the
    /// lid is closed (FR-494a).
    var conditions: @Sendable (String) -> MacConditions = { MacConditions.now(app: $0) }
    /// Whether the lid is closed now (nil: no lid); one registry read, so asked after every script.
    var lidClosed: @Sendable () -> Bool? = { PowerReader.lidClosed() }
    /// Where the lines go (tests pass their own).
    var log: EventLog = .shared

    func run(_ script: String, _ args: [String]) async throws -> String {
        let clock = ContinuousClock()
        let start = clock.now
        var left = timeout
        if let app {
            // The permission check asks macOS, which waits on the app itself: while the Mac is
            // locked a napping Safari held it past the relay's 30 s (2026-11-17), and with the lid
            // closed and no display on, a Safari whose main thread had stopped held it for minutes
            // (2026-11-29). So it shares the script's limit, and one check per app is in flight
            // (FR-493). An unknown answer (nil) still runs the script, as before; only no answer
            // stops it.
            let answer = try await CallSteps.step("Automation check") {
                let answer = await checks.check(app, within: timeout, automation)
                // Cancelled (the call's own limit, the relay): Latchkey stopped waiting, not macOS.
                if Task.isCancelled { throw CancellationError() }
                return answer
            }
            switch answer {
            case .unanswered(let after, let earlier):
                let state = conditions(app)
                let what =
                    earlier
                    ? "The Automation check for \(app), asked \(CallSteps.seconds(after)) ago for an earlier call, still hasn't answered"
                    : "The Automation check for \(app) didn't answer within \(CallSteps.seconds(after))"
                // FR-494: the Mac's state with it, as macOS's log showed it and Latchkey's didn't.
                log.record(.permissions, "\(what); the script didn't run (\(state.line))", error: true)
                throw ScriptError.timedOut(
                    Unanswered(
                        step: .automationCheck, after: after, earlier: earlier, lidClosed: state.lidClosed == true))
            case .answered(let a):
                if a == .notAsked { throw ScriptError.notAllowed }
            }
            left = max(timeout - (clock.now - start), .seconds(2))
        }
        let lines = script.split(separator: "\n", omittingEmptySubsequences: false).flatMap { ["-e", String($0)] }
        let r: ProcessResult
        do {
            r = try await CallSteps.step("osascript") {
                try await ProcessCommands.launch("/usr/bin/osascript", lines + ["--"] + args, timeout: left)
            }
        } catch {
            throw ScriptError.failed(error.localizedDescription)
        }
        // Ended because the call was cancelled: Latchkey's own stop, never the app's error (a
        // click cut off by the relay was kept as "Safari reported a problem: …CancellationError",
        // 2026-11-28).
        if Task.isCancelled { throw CancellationError() }
        if r.timedOut { throw unanswered(.script, after: clock.now - start) }
        guard r.status == 0 else {
            let message = r.errorText
            if message.contains("-1743") { throw ScriptError.notAllowed }
            if message.contains("-1712") { throw unanswered(.appleEvent, after: clock.now - start) }
            throw ScriptError.failed(message)
        }
        answered(after: clock.now - start)
        return r.outputText
    }

    /// FR-494a: with the lid closed, an answer is logged too, with the Mac's state, so one run with
    /// the lid closed shows when the app answered as well as when it didn't (whether a
    /// closed lid with no display on should count as a locked Mac).
    private func answered(after: Duration) {
        guard let app, !ScriptLooks.repeated, lidClosed() == true else { return }
        log.record(.app, "\(app) answered Latchkey's script in \(CallSteps.seconds(after)) (\(conditions(app).line))")
    }

    /// A script that ran out of time, logged with the Mac's state (FR-494).
    private func unanswered(_ step: Unanswered.Step, after: Duration) -> ScriptError {
        var u = Unanswered(step: step, after: after)
        if let app {
            let state = conditions(app)
            u.lidClosed = state.lidClosed == true
            let what =
                step == .script ? "didn't finish Latchkey's script" : "didn't answer one of the script's Apple Events"
            log.record(
                .app, "\(app) \(what) within \(CallSteps.seconds(after)) (\(state.line))", error: true)
        }
        return ScriptError.timedOut(u)
    }
}

/// A script that looks for something again and again, for hours: its answers aren't logged each time.
enum ScriptLooks {
    @TaskLocal static var repeated = false
}

/// The answer of work that may never come back (a blocking Apple call behind a continuation),
/// or nil once `limit` passes. After that the work is cancelled and its late answer dropped.
enum Deadline {
    static func first<T: Sendable>(within limit: Duration, _ work: @escaping @Sendable () async -> T?) async -> T? {
        await first(within: limit, clock: ContinuousClock(), work)
    }

    /// Work that must be done even when the caller is cancelled (emptying a secret Latchkey
    /// typed): it runs in a task of its own, which doesn't take the caller's
    /// cancellation (a script in `osascript` would be ended at once), and the caller waits for it,
    /// cancelled or not, at most `limit`.
    static func shielded<T: Sendable>(
        within limit: Duration, clock: any Clock<Duration> = ContinuousClock(),
        _ work: @escaping @Sendable () async -> T?
    ) async -> T? {
        await Task { await first(within: limit, clock: clock, work) }.value
    }

    /// The same, with the limit measured on `clock`: tests pass one they move by hand, so no test
    /// waits out a limit or measures one in real time (spec 016 FR-1602). `givingUp` runs once
    /// when the caller stops waiting (the limit, or the caller cancelled), before the work is
    /// cancelled: what it reads of the work is as it was then, not after the work unwound.
    static func first<T: Sendable>(
        within limit: Duration, clock: any Clock<Duration>, givingUp: (@Sendable () -> Void)? = nil,
        _ work: @escaping @Sendable () async -> T?
    ) async -> T? {
        let once = Once<T>()
        let worker = Worker()
        // A cancelled caller stops waiting at once, and the work is cancelled too (a call the
        // relay gave up on held Safari's turn for the Automation check's whole limit).
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<T?, Never>) in
                once.set(done)
                worker.add(Task { once.finish(await work()) })
                worker.add(
                    Task {
                        try? await clock.sleep(for: limit)
                        once.finish(nil, first: givingUp)
                        worker.cancel()
                    })
            }
        } onCancel: {
            once.finish(nil, first: givingUp)
            worker.cancel()
        }
    }

    /// The work's task and the limit's, cancelled together, whether the cancellation comes
    /// before or after they start.
    private final class Worker: @unchecked Sendable {
        private let lock = NSLock()
        private var tasks: [Task<Void, Never>] = []
        private var cancelled = false

        func add(_ t: Task<Void, Never>) {
            let now = lock.withLock {
                tasks.append(t)
                return cancelled
            }
            if now { t.cancel() }
        }

        func cancel() {
            let all = lock.withLock {
                cancelled = true
                return tasks
            }
            for t in all { t.cancel() }
        }
    }

    /// Resumes the continuation once: with the first answer, or nil at the limit.
    private final class Once<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var done: CheckedContinuation<T?, Never>?

        func set(_ c: CheckedContinuation<T?, Never>) { lock.withLock { done = c } }

        /// `first` runs only when this finish is the one that answers, before it does.
        func finish(_ value: T?, first: (() -> Void)? = nil) {
            let c = lock.withLock {
                let c = done
                done = nil
                return c
            }
            guard let c else { return }
            first?()
            c.resume(returning: value)
        }
    }
}

/// Runs a helper program (mdfind and the like). A protocol so tests can stand in.
protocol CommandRunner: Sendable {
    /// Runs the program and returns its output; throws if it fails or passes the deadline.
    func run(_ executable: String, _ args: [String], timeout: Duration) async throws -> String
}

struct ProcessResult: Sendable {
    var status: Int32
    var output: Data
    var error: Data
    var timedOut: Bool

    /// Output as text, without the final line break.
    var outputText: String {
        var text = String(decoding: output, as: UTF8.self)
        if text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    var errorText: String {
        String(decoding: error, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum CommandError: Error, Equatable {
    case timedOut
    case failed(String)
}

struct ProcessCommands: CommandRunner {
    func run(_ executable: String, _ args: [String], timeout: Duration) async throws -> String {
        let r = try await Self.launch(executable, args, timeout: timeout)
        if r.timedOut { throw CommandError.timedOut }
        guard r.status == 0 else { throw CommandError.failed(r.errorText) }
        return r.outputText
    }

    /// Runs a program off the main thread, reading its output as it comes so a large output
    /// can't stall it, and ends it at the deadline, or at once when the call it serves is
    /// cancelled (the relay gave up, or the Owner turned the capability off: FR-066).
    static func launch(_ executable: String, _ args: [String], timeout: Duration) async throws -> ProcessResult {
        let running = Running()
        return try await withTaskCancellationHandler {
            try await launch(executable, args, timeout: timeout, running: running)
        } onCancel: {
            running.cancel()
        }
    }

    /// The program of one launch, so a cancellation can end it whether it comes before or after
    /// the program starts.
    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var pid: pid_t?
        private var ended = false
        private var cancelled = false

        func started(_ p: pid_t) {
            lock.withLock {
                pid = p
                if cancelled { Darwin.kill(p, SIGTERM) }
            }
        }

        /// The program ended and was reaped: its number may belong to another program now.
        func exited() { lock.withLock { ended = true } }

        /// Ends the program (SIGTERM, as Process.terminate) unless it already ended.
        func terminate() {
            lock.withLock {
                if let pid, !ended { Darwin.kill(pid, SIGTERM) }
            }
        }

        /// Ends the program for certain (SIGKILL), unless it already ended.
        func kill() {
            lock.withLock {
                if let pid, !ended { Darwin.kill(pid, SIGKILL) }
            }
        }

        func cancel() {
            lock.withLock { cancelled = true }
            terminate()
        }
    }

    private static func launch(_ executable: String, _ args: [String], timeout: Duration, running: Running)
        async throws -> ProcessResult
    {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global().async {
                let started: Spawn.Started
                do { started = try Spawn.start(executable, args) } catch {
                    cont.resume(throwing: error)
                    return
                }
                running.started(started.pid)
                let timedOut = Flag()
                let timer = DispatchWorkItem {
                    timedOut.set()
                    running.terminate()
                    // A program that ignores SIGTERM (or a child of it holding the output open)
                    // still ends (Constitution II).
                    DispatchQueue.global().asyncAfter(deadline: .now() + 3) { running.kill() }
                }
                let c = timeout.components
                DispatchQueue.global().asyncAfter(
                    deadline: .now() + Double(c.seconds) + Double(c.attoseconds) / 1e18, execute: timer)
                let errData = Box()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    errData.data = started.error.readDataToEndOfFile()
                    group.leave()
                }
                let outData = started.output.readDataToEndOfFile()
                group.wait()
                let status = Spawn.wait(started.pid) { running.exited() }
                timer.cancel()
                cont.resume(
                    returning: ProcessResult(
                        status: status, output: outData, error: errData.data, timedOut: timedOut.isSet))
            }
        }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }

    private final class Box: @unchecked Sendable {
        var data = Data()
    }
}

/// One caller at a time, in order, each waiting at most a limit for its turn (Constitution II):
/// two chats picking the owner's Safari tabs at once must not interleave a pick and an action
/// (a click meant for one site's tab landed on another chat's checkout, 2026-11-19).
actor TakingTurns {
    private var busy = false
    private var waiting: [(id: UInt64, turn: CheckedContinuation<Bool, Never>)] = []
    private var nextID: UInt64 = 0

    /// Waits for its turn up to `limit`; false when it didn't come (then nothing is held).
    func enter(within limit: Duration) async -> Bool {
        if !busy {
            busy = true
            return true
        }
        nextID += 1
        let id = nextID
        return await withCheckedContinuation { (turn: CheckedContinuation<Bool, Never>) in
            waiting.append((id, turn))
            Task {
                try? await Task.sleep(for: limit)
                await self.giveUp(id)
            }
        }
    }

    private func giveUp(_ id: UInt64) {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: i).turn.resume(returning: false)
    }

    /// Ends the turn: the next caller's starts.
    func leave() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().turn.resume(returning: true) }
    }
}

/// Starts a program with its arguments exactly as given. Foundation's Process hands arguments
/// over as file-system names, which macOS decomposes: "é" reached Safari as "e" and U+0301, so a
/// site comparing what was typed saw other text (0.8.246, 2026-11-26; Messages, Notes and
/// Reminders got their text the same way). posix_spawn takes the UTF-8 bytes as they are.
enum Spawn {
    struct Started {
        let pid: pid_t
        let output: FileHandle
        let error: FileHandle
    }

    struct Failed: Error, LocalizedError {
        let code: Int32
        let executable: String
        var errorDescription: String? { "Couldn't start \(executable): \(String(cString: strerror(code)))" }
    }

    /// Starts `executable` with `args`, Latchkey's environment, input from /dev/null, and its
    /// output and errors in pipes. Every other descriptor stays closed in the program.
    static func start(_ executable: String, _ args: [String]) throws -> Started {
        var out: [Int32] = [-1, -1]
        var err: [Int32] = [-1, -1]
        guard pipe(&out) == 0 else { throw Failed(code: errno, executable: executable) }
        guard pipe(&err) == 0 else {
            let code = errno
            close(out[0])
            close(out[1])
            throw Failed(code: code, executable: executable)
        }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, out[1], 1)
        posix_spawn_file_actions_adddup2(&actions, err[1], 2)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Only the three descriptors above reach the program, and it starts with no signal
        // blocked or ignored, as Process starts one: a dispatch thread's blocked signals would
        // otherwise pass on, and the deadline's SIGTERM would not end it (security review
        // 2026-11-26).
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        posix_spawnattr_setflags(
            &attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + args).map { strdup($0) } + [nil]
        defer { for a in argv { free(a) } }
        // Latchkey's own environment, as Process passes it.
        let envp: [UnsafeMutablePointer<CChar>?] =
            ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for e in envp { free(e) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
        close(out[1])
        close(err[1])
        guard code == 0 else {
            close(out[0])
            close(err[0])
            throw Failed(code: code, executable: executable)
        }
        return Started(
            pid: pid, output: FileHandle(fileDescriptor: out[0], closeOnDealloc: true),
            error: FileHandle(fileDescriptor: err[0], closeOnDealloc: true))
    }

    /// Waits for the program to end and reaps it; answers its exit status, or the signal that
    /// ended it (as Process's terminationStatus). `ended` runs once it has ended but before it is
    /// reaped, while its number still can't be another program's (security review 2026-11-26).
    static func wait(_ pid: pid_t, ended: () -> Void = {}) -> Int32 {
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
        ended()
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1, errno == EINTR {}
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : signal
    }
}
