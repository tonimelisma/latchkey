import Foundation
import Testing

@testable import Latchkey

/// Problem reports of 2026-11-29 (Mac app 0.8.266, Mac unlocked, lid closed with keep-awake on):
/// Safari stopped answering Apple Events for minutes; every call waited 25 s for macOS's
/// Automation check, each left a thread blocked on it, and `browser_look tabs` failed with the
/// rest. A call while the check is known to hang answers at once (FR-493), the Mac's state is
/// said with it (FR-494), and the tab list doesn't wait on Claude's tab (FR-495).
@Suite struct SafariWedgeTests {
    /// How many checks were asked, and whether the one in flight may answer yet.
    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var released = false
        var checks: Int { lock.withLock { count } }
        func release() { lock.withLock { released = true } }

        /// A check that answers `answer` once released (never, unless released).
        func check(_ answer: Permissions.Automation?) -> @Sendable (String) async -> Permissions.Automation? {
            { [self] _ in
                lock.withLock { count += 1 }
                while !lock.withLock({ released }) { try? await Task.sleep(for: .milliseconds(10)) }
                return answer
            }
        }
    }

    static let quiet = MacConditions(
        lidClosed: false, activeDisplays: 1, onlineDisplays: 1, locked: false, memoryPressure: 1, appPID: nil,
        appRunning: nil)

    func runner(
        _ asked: Asked, gate: AutomationChecks, limit: Duration = .milliseconds(400), state: MacConditions = quiet
    )
        -> OSAScriptRunner
    {
        OSAScriptRunner(
            app: "com.example.wedged", timeout: limit, automation: asked.check(.allowed), checks: gate,
            conditions: { _ in state })
    }

    static let script = "on run argv\nreturn \"ran\"\nend run"

    /// Each of the reports' calls waited the check's whole 25 s while Safari didn't answer
    /// (10:33:36 to 10:35:15, three calls in a row): the second call answers at once, says how
    /// long the check has gone unanswered, and asks macOS nothing more.
    // Validates: FR-493
    @Test func aCallWhileTheAutomationCheckHangsAnswersAtOnce() async throws {
        let asked = Asked()
        defer { asked.release() }
        let r = runner(asked, gate: AutomationChecks(), limit: .seconds(1))
        await #expect(throws: ScriptError.self) { try await r.run(Self.script, []) }
        let start = ContinuousClock.now
        do {
            _ = try await r.run(Self.script, [])
            Issue.record("the script ran though the check never answered")
        } catch ScriptError.timedOut(let u) {
            let took = ContinuousClock.now - start
            #expect(took < .milliseconds(500), "answered at once, not after another limit: \(took)")
            #expect(u.step == .automationCheck)
            #expect(u.earlier, "the check was asked for an earlier call")
            #expect(u.after >= .seconds(1), "how long the check has gone unanswered: \(u.after)")
        }
        #expect(asked.checks == 1, "one check in flight, never one more blocked thread per call")
    }

    /// Once the hung check answers, the next call asks again and runs.
    // Validates: FR-493
    @Test func aCheckThatAnswersLateLetsTheNextCallThrough() async throws {
        let asked = Asked()
        let gate = AutomationChecks()
        let r = runner(asked, gate: gate)
        await #expect(throws: ScriptError.self) { try await r.run(Self.script, []) }
        asked.release()
        var answered = false
        for _ in 0..<200 where !answered {
            answered = !gate.isWaiting(on: "com.example.wedged")
            if !answered { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(answered, "the late answer ends the wait")
        // The next call through the same gate, with a script limit a busy runner's first real
        // osascript fits in (main's CI, 2026-11-30: 3.2 s against the 400 ms meant for the hung
        // check above).
        #expect(try await runner(asked, gate: gate, limit: .seconds(20)).run(Self.script, []) == "ran")
        #expect(asked.checks == 2)
    }

    /// Calls at the same moment share the one check and its answer.
    // Validates: FR-493
    @Test func callsAtTheSameTimeShareOneCheck() async throws {
        let asked = Asked()
        let r = runner(asked, gate: AutomationChecks(), limit: .seconds(10))
        async let a = r.run(Self.script, [])
        async let b = r.run(Self.script, [])
        try await Task.sleep(for: .milliseconds(100))
        asked.release()
        #expect(try await [a, b] == ["ran", "ran"])
        #expect(asked.checks == 1)
    }

    /// The reports' Mac had its lid closed, no display on, and was unlocked; nothing said so. A
    /// hung check's answer says the lid, and its log line the whole state.
    // Validates: FR-494
    @Test func aHungCheckSaysTheMacsState() async throws {
        let asked = Asked()
        defer { asked.release() }
        let closed = MacConditions(
            lidClosed: true, activeDisplays: 0, onlineDisplays: 1, locked: false, memoryPressure: 2, appPID: 26033,
            appRunning: .seconds(26 * 3600 + 120))
        #expect(
            closed.line
                == "lid closed; 0 of 1 displays on; unlocked; memory pressure warning; the app is process 26033, running 1 day 2 hours"
        )
        #expect(
            Self.quiet.line == "lid open; 1 of 1 displays on; unlocked; memory pressure normal; the app isn't running")
        let r = runner(asked, gate: AutomationChecks(), state: closed)
        do {
            _ = try await r.run(Self.script, [])
            Issue.record("the script ran though the check never answered")
        } catch ScriptError.timedOut(let u) {
            #expect(u.lidClosed)
            let text = BrowserCapability.unanswered(u)
            #expect(text.contains("The Mac's lid is closed"), "\(text)")
        }
    }

    /// Issue #21: whether a closed lid with no display on should count as a locked Mac needs the
    /// answers with the lid closed as well as the hangs. With the lid closed each answer is one line
    /// with the Mac's state (an external display on or not); with it open, none.
    // Validates: FR-494a
    @Test func withTheLidClosedEachAnswerIsLoggedWithTheMacsState() async throws {
        let asked = Asked()
        asked.release()
        let closed = MacConditions(
            lidClosed: true, activeDisplays: 1, onlineDisplays: 1, locked: false, memoryPressure: 1, appPID: 4242,
            appRunning: .seconds(90))
        for lid in [true, false] {
            let events = EventLog()
            // A real osascript that must answer: the limit isn't what is tested, so it is one a
            // busy runner fits in (14.9 s on GitHub's Mac runner, 2026-11-30, against 10 s).
            var r = runner(asked, gate: AutomationChecks(), limit: .seconds(60), state: closed)
            r.lidClosed = { lid }
            r.log = events
            #expect(try await r.run(Self.script, []) == "ran")
            let lines = events.shown(category: "app", limit: 10).map(\.result)
            if lid {
                #expect(lines.count == 1, "\(lines)")
                let line = lines.first ?? ""
                #expect(line.hasPrefix("com.example.wedged answered Latchkey's script in "), "\(line)")
                #expect(
                    line.hasSuffix(
                        "(lid closed; 1 of 1 displays on; unlocked; memory pressure normal; the app is process 4242, running 1 minute)"
                    ), "\(line)")
            } else {
                #expect(lines.isEmpty, "nothing logged with the lid open: \(lines)")
            }
        }
    }

    /// Latchkey's log says when the lid closes and opens (the reports' Mac's log didn't).
    // Validates: FR-673
    @Test func theLidIsSaidInLatchkeysLog() {
        #expect(LidState.line(closed: true).hasPrefix("The Mac's lid is closed"))
        #expect(LidState.line(closed: false) == "The Mac's lid is open")
        let changes = Changes<Bool>()
        #expect(
            [false, false, true, true, false].filter { changes.changed($0) } == [false, true, false], "once per change")
    }

    /// The tool's answer to a call that found the check already hung.
    // Validates: FR-493
    @Test func theAnswerSaysTheCheckWasAlreadyUnanswered() {
        let text = BrowserCapability.unanswered(Unanswered(step: .automationCheck, after: .seconds(62), earlier: true))
        #expect(text.contains("hasn't answered for 62.0 seconds"), "\(text)")
        #expect(text.contains("nothing was done in Safari"), "\(text)")
    }
}

/// `browser_look tabs` lists Safari's tabs from Safari's own window and tab properties, then finds
/// Claude's tab again to mark it; that second step runs a script in the page, so a page that
/// didn't answer took the list with it (FR-495).
@MainActor @Suite struct TabListWithoutClaudesTabTests {
    /// The stand-in Safari, whose tab check never answers when `hang` is set, answers late (and
    /// can't be stopped, as an answer already on its way) when `late` is, and first opens a tab
    /// at the window's start when `insert` is.
    final class HangingSurvey: ScriptRunner, @unchecked Sendable {
        let fake: FakeSafariTabs
        private let lock = NSLock()
        private var hanging = false
        private var answeringLate = false
        private var inserting = false
        var hang: Bool {
            get { lock.withLock { hanging } }
            set { lock.withLock { hanging = newValue } }
        }
        var late: Bool {
            get { lock.withLock { answeringLate } }
            set { lock.withLock { answeringLate = newValue } }
        }
        var insert: Bool {
            get { lock.withLock { inserting } }
            set { lock.withLock { inserting = newValue } }
        }
        init(_ fake: FakeSafariTabs) { self.fake = fake }

        func run(_ script: String, _ args: [String]) async throws -> String {
            if script == SafariBrowser.Script.tabSurvey {
                if hang { try await Task.sleep(for: .seconds(3600)) }
                if late {
                    let until = ContinuousClock.now + .milliseconds(800)
                    while ContinuousClock.now < until { try? await Task.sleep(for: .milliseconds(20)) }
                }
                if insert {
                    insert = false
                    fake.windows[0].tabs.insert(
                        FakeSafariTabs.FakeTab(url: "https://new.example.com/", title: "New", owner: "owner"), at: 0)
                }
            }
            return try await fake.run(script, args)
        }
    }

    static let three = ["https://mail.example.com/", "https://news.example.com/", "https://shop.example.com/"]

    /// Security review 2026-11-29: the tab list gives up on finding Claude's tab, and a call after
    /// it picks another; the abandoned finding, answered late, must not move Claude's pick back.
    // Validates: FR-495
    @Test(.timeLimit(.minutes(1))) func aLateFindingDoesntMoveClaudesNextPick() async throws {
        let fake = FakeSafariTabs(userTabs: Self.three)
        let runner = HangingSurvey(fake)
        let b = SafariBrowser(
            scripts: runner, settleLimit: .seconds(3), isLocked: { false }, relocateLimit: .milliseconds(300))
        try await b.pick("10.2")
        runner.late = true
        _ = try await b.listTabs()
        runner.late = false
        try await b.pick("10.3")
        try await Task.sleep(for: .milliseconds(1500))
        #expect(await b.working() == "10.3", "the late answer about 10.2 left the new pick alone")
    }

    /// Security review 2026-11-29: a tab opened between the list and finding Claude's tab moved
    /// Claude's tab one place on, and the mark went on the list's row at the new place, another
    /// tab. The list's own window must have as many tabs as the finding saw.
    // Validates: FR-495
    @Test func aListOlderThanTheFindingMarksNoTab() async throws {
        let fake = FakeSafariTabs(userTabs: Self.three)
        let runner = HangingSurvey(fake)
        let b = SafariBrowser(scripts: runner, settleLimit: .seconds(3), isLocked: { false })
        try await b.pick("10.2")
        runner.insert = true
        let list = try await b.listTabs()
        #expect(await b.working() == "10.3", "found again at its new place")
        #expect(!list.windows.flatMap(\.tabs).contains { $0.working }, "the older list has another tab at 10.3")
    }

    // Validates: FR-495
    @Test(.timeLimit(.minutes(1))) func theTabListAnswersWhenClaudesTabDoesntAnswer() async throws {
        let fake = FakeSafariTabs()
        let runner = HangingSurvey(fake)
        let b = SafariBrowser(
            scripts: runner, settleLimit: .seconds(3), isLocked: { false }, relocateLimit: .milliseconds(300))
        try await b.pick("10.2")
        #expect(try await b.listTabs().windows.flatMap(\.tabs).contains { $0.working }, "found again: marked")
        runner.hang = true
        let start = ContinuousClock.now
        let list = try await b.listTabs()
        let took = ContinuousClock.now - start
        #expect(took < .seconds(10), "the list doesn't wait on the page (it would for an hour): \(took)")
        #expect(list.windows.flatMap(\.tabs).count == fake.windows.flatMap(\.tabs).count, "every tab listed")
        #expect(!list.windows.flatMap(\.tabs).contains { $0.working }, "not found again in time: none marked")
    }
}
