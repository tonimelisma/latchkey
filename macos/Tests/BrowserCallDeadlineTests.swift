import Foundation
import Testing

@testable import Latchkey

/// Problem reports of 2026-11-28/29 (Mac app 0.8.266): what Claude is told when a browser call runs
/// out of time must be true, name the step that hung and the time it really took (FR-490), come
/// before the relay's 30 s (FR-491), and the call's steps must be kept with it (FR-492).
@MainActor @Suite struct BrowserCallDeadlineTests {
    func tools(_ runner: any ScriptRunner, own: OwnPages = OwnPages(cookies: { [] })) -> [String: ToolEntry] {
        // Unlocked, whatever this Mac's screen is: a locked one answers differently (FR-430).
        let b = SafariBrowser(scripts: runner, settleLimit: .seconds(3), isLocked: { false })
        let all =
            BrowserCapability.readTools(browser: b, own: own) + BrowserCapability.writeTools(browser: b, own: own)
        return Dictionary(uniqueKeysWithValues: all.map { ($0.tool.name, $0) })
    }

    /// browser_timeout_said_the_page_was_busy (2026-11-29): the Automation check itself didn't
    /// answer, the script never ran, and Claude was told "it answered the quick check first, so the
    /// page was busy".
    // Validates: FR-490
    @Test func anAutomationCheckThatDoesntAnswerIsNamedAsThat() async {
        let runner = OSAScriptRunner(
            app: "com.example.never", timeout: .milliseconds(300),
            automation: { _ in
                try? await Task.sleep(for: .seconds(3600))
                return nil
            }, checks: AutomationChecks())
        let own = OwnPages(cookies: { [] })
        defer { own.closeAll() }
        let r = await tools(runner, own: own)["browser_look"]!.handler(.object(["tab": .string("10.2")]))
        let text = r.content.jsonText
        #expect(r.isError)
        #expect(!text.contains("quick check first"), "\(text)")
        #expect(text.contains("Automation check"), "\(text)")
        // The time it really waited: at least the limit (0.5 s on GitHub's Mac runner, 2026-11-29).
        let waited = text.firstMatch(of: /within (\d+\.\d) seconds/).flatMap { Double($0.1) }
        #expect((waited ?? 0) >= 0.3, "the time it really waited: \(text)")
        #expect(text.contains("nothing was done"), "\(text)")
    }

    /// Owner-tab calls said "within 10 seconds" and really took 20 s (2026-11-28): the answer says
    /// how long Latchkey waited.
    // Validates: FR-490
    @Test func aBusyOwnersTabSaysHowLongLatchkeyWaited() async throws {
        let fake = FakeSafariTabs()
        let t = tools(fake)
        _ = await t["browser_look"]!.handler(.object(["tab": .string("10.2")]))
        fake.windows[0].tabs[1].waiting = true
        let r = await t["browser_look"]!.handler(.object(["tab": .string("10.2")]))
        let text = r.content.jsonText
        #expect(r.isError)
        #expect(!text.contains("within 10 seconds"), "it answered at once: \(text)")
        #expect(text.firstMatch(of: /Latchkey waited \d+\.\d seconds in all/) != nil, "\(text)")
        #expect(text.contains("nothing was done"), "\(text)")
    }

    /// browser_click_cancelled_by_the_relay (2026-11-28): a click in Claude's Safari tab ran for
    /// 30,035 ms, the relay cancelled it, and the answer kept was "Safari reported a problem: …
    /// Swift.CancellationError", though the click had happened. The call answers by its own limit,
    /// says which step was running, and that the click may have happened.
    // Validates: FR-491
    @Test func aClickThatHangsIsAnsweredByTheLimitAndMayHaveHappened() async throws {
        let stall = StallingSafari(
            FakeSafariTabs(),
            on: { script, args in
                script == SafariBrowser.Script.tabJavaScript && args.count > 5 && args[5].contains("e.click()")
            })
        let t = tools(stall)
        let clock = ManualClock()
        let steps = CallSteps()
        let call = Task {
            await CallSteps.$current.withValue(steps) {
                await BrowserCapability.CallLimit.$clock.withValue(clock) {
                    await t["browser_act"]!.handler(
                        .object(["action": .string("click"), "tab": .string("10.2"), "ref": .string("e1")]))
                }
            }
        }
        #expect(await stall.waitUntilStalled(), "the click script started")
        #expect(await clock.waitForSleepers(1), "the call's limit is running")
        clock.advance(by: BrowserCapability.CallLimit.limit)
        let r = try #require(await answered(call), "the call answered by its limit")
        let text = r.content.jsonText
        #expect(r.isError)
        #expect(!text.contains("reported a problem") && !text.contains("CancellationError"), "\(text)")
        #expect(text.contains("27"), "the limit: \(text)")
        #expect(text.contains("click script"), "the step that was running: \(text)")
        #expect(text.contains("may already have happened"), "\(text)")
        // The acting step is the click's do JavaScript, inside the click script.
        let names = steps.list.map(\.name)
        let click = try #require(names.firstIndex(of: "click script"), "\(names)")
        let acting = try #require(steps.list.lastIndex { $0.acts == true }, "\(names)")
        #expect(acting > click && steps.list[acting].name == "do JavaScript", "\(names)")
    }

    /// The same, when what hung came before the action: nothing was done.
    // Validates: FR-491
    @Test func aCallThatHangsBeforeItsActionSaysNothingWasDone() async throws {
        let fake = FakeSafariTabs()
        let t = tools(StallingSafari(fake, on: { _, _ in false }))
        _ = await t["browser_look"]!.handler(.object(["tab": .string("10.2")]))
        let stall = StallingSafari(fake, on: { script, _ in script == SafariBrowser.Script.tabSurvey })
        let clock = ManualClock()
        let t2 = tools(stall)
        let call = Task {
            await BrowserCapability.CallLimit.$clock.withValue(clock) {
                await t2["browser_act"]!.handler(
                    .object(["action": .string("click"), "tab": .string("10.2"), "ref": .string("e1")]))
            }
        }
        #expect(await stall.waitUntilStalled())
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: BrowserCapability.CallLimit.limit)
        let r = try #require(await answered(call))
        let text = r.content.jsonText
        #expect(r.isError && text.contains("nothing was done"), "\(text)")
        #expect(!text.contains("may already have happened"), "\(text)")
    }

    /// FR-492: each step of a call is kept with its time, the action's script marked as acting.
    // Validates: FR-492
    @Test func aClicksStepsAreKeptWithTheirTimes() async throws {
        let t = tools(FakeSafariTabs())
        let steps = CallSteps()
        let r = await CallSteps.$current.withValue(steps) {
            await t["browser_act"]!.handler(
                .object(["action": .string("click"), "tab": .string("10.2"), "ref": .string("e1")]))
        }
        #expect(!r.isError, "\(r.content.jsonText)")
        let names = steps.list.map(\.name)
        #expect(names.contains("tab survey"), "\(names)")
        #expect(names.contains("click script"), "\(names)")
        #expect(names.contains { $0.contains("waiting for the page") }, "\(names)")
        #expect(steps.list.allSatisfy { $0.ms != nil }, "every step ended")
        #expect(steps.list.filter { $0.acts == true }.map(\.name) == ["do JavaScript"], "only the click's script acts")
    }

    /// Waits up to 10 s of real time for the call's answer; nil when it doesn't come.
    func answered(_ call: Task<ToolResult, Never>) async -> ToolResult? {
        await Deadline.first(within: .seconds(10)) { await call.value }
    }
}

/// What `BrowserCapability.run` answers for a timeout or a cancellation (FR-490, FR-491), off the
/// main actor as the tools call it.
struct BrowserRunTests {
    /// A script stopped at its limit says the limit it really had, not a fixed "25 seconds".
    // Validates: FR-490
    @Test func aScriptPastItsLimitSaysHowLongItRan() async {
        let runner = OSAScriptRunner(timeout: .milliseconds(500))
        let r = await BrowserCapability.run {
            _ = try await runner.run("delay 5", [])
            return .text("finished")
        }
        let text = r.content.jsonText
        #expect(r.isError)
        #expect(!text.contains("25 seconds") && !text.contains("quick check first"), "\(text)")
        // The time it really took: at least the limit, plus however long osascript takes to start
        // and end (12 s on GitHub's Mac runner, 2026-11-29), never a fixed figure.
        let said = text.firstMatch(of: /within (\d+\.\d) seconds/).flatMap { Double($0.1) }
        #expect((said ?? 0) >= 0.5, "\(text)")
    }

    /// A call the relay cancels is Latchkey's own stop, never "Safari reported a problem".
    // Validates: FR-491
    @Test func aCancelledCallIsNeverSafarisProblem() async {
        let call = Task {
            await BrowserCapability.run {
                try await Task.sleep(for: .seconds(60))
                return .text("finished")
            }
        }
        call.cancel()
        let r = await call.value
        let text = r.content.jsonText
        #expect(r.isError)
        #expect(!text.contains("reported a problem") && !text.contains("CancellationError"), "\(text)")
        #expect(text.contains("stopped"), "\(text)")
    }
}

/// A call's steps reach the activity entry and a problem report's machine part (FR-492).
struct CallStepsRecordTests {
    // Validates: FR-492
    @Test func stepsTravelWithTheCallInAReportPart() async throws {
        var entry = Activity(
            at: Date(timeIntervalSince1970: 1_700_000_000), tool: "browser_act", arguments: "{}",
            result: #"[{"type":"text","text":"ok"}]"#, isError: false, durationMS: 1200, callID: "c1")
        entry.steps = [
            .init(name: "Automation check", at: 0, ms: 5, depth: 1),
            .init(name: "click script", at: 5, ms: 1100, depth: 0, acts: true),
        ]
        let sealed = try JSONDecoder().decode(Activity.self, from: try JSONEncoder().encode(entry))
        #expect(sealed.steps == entry.steps, "kept in the sealed entry")
        let old = try JSONDecoder().decode(
            Activity.self,
            from: Data(
                #"{"id":"\#(UUID().uuidString)","at":0,"tool":"t","arguments":"","result":"","isError":false,"durationMS":1}"#
                    .utf8))
        #expect(old.steps == nil, "an entry from before steps opens")
        let kept = entry
        let r = await ReportPart.answer(
            .object([
                "since": .number(1_699_999_999_000), "until": .number(1_700_000_001_000),
                "call_ids": .array([.string("c1")]),
            ]),
            entries: { _, _ in [kept] }, readLimit: .seconds(30), pages: { _ in .init(pages: [], notes: []) })
        struct Part: Decodable {
            struct Call: Decodable { var steps: [CallSteps.Step]? }
            var calls: [Call]
        }
        let part = try JSONDecoder().decode(Part.self, from: Data(r.plainText.utf8))
        #expect(part.calls.first?.steps == entry.steps, "\(r.plainText)")
    }
}

/// Plays Safari through `inner`, except that a script `on` picks never answers until the call is
/// cancelled, as Safari's Apple Event handling did on 2026-11-28.
final class StallingSafari: ScriptRunner, @unchecked Sendable {
    let inner: any ScriptRunner
    let on: @Sendable (String, [String]) -> Bool
    private let lock = NSLock()
    private var stalled = false

    init(_ inner: any ScriptRunner, on: @escaping @Sendable (String, [String]) -> Bool) {
        self.inner = inner
        self.on = on
    }

    func run(_ script: String, _ args: [String]) async throws -> String {
        if on(script, args) {
            lock.withLock { stalled = true }
            try await Task.sleep(for: .seconds(3600))
        }
        return try await inner.run(script, args)
    }

    /// Waits up to 10 s of real time for a script to stall.
    func waitUntilStalled() async -> Bool {
        let giveUp = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < giveUp {
            if lock.withLock({ stalled }) { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }
}

/// Security review 2026-11-29: every step that may carry out Claude's action counts as one, or a
/// call cut off at its limit says "nothing was done" after the action ran (FR-491).
@MainActor @Suite struct ActingStepsTests {
    // Validates: FR-491
    @Test func anActingStepCountsWhenTheListIsFullOrInsideAFoldedWait() async throws {
        let full = CallSteps()
        try await CallSteps.$current.withValue(full) {
            for _ in 0..<CallSteps.maxSteps { await CallSteps.step("reading") {} }
            try await CallSteps.step("click script", acts: true) {}
        }
        #expect(full.leftOut == 1)
        #expect(full.actionStarted, "the 61st step acted")
        let folded = CallSteps()
        try await CallSteps.$current.withValue(folded) {
            try await CallSteps.step("waiting", folded: true) {
                try await CallSteps.step("click script", acts: true) {}
            }
        }
        #expect(folded.actionStarted, "an acting step inside a folded wait")
    }

    /// Answering a dialog Claude's page holds lets the page go on: it is Claude's action.
    // Validates: FR-491
    @Test func answeringAHeldDialogActs() async throws {
        let b = LockedBrowser(cookies: { [] }, holdLimit: .seconds(300), presetWindow: .seconds(5))
        b.name = "ptest"
        defer { b.discard() }
        _ = try await b.open(html: "<title>Cart</title><p>Pajamas</p>", base: URL(string: "https://shop.example/")!)
        _ = try await b.run("setTimeout(function () { document.title = 'asked:' + confirm('Remove item?') }, 50); 1")
        let deadline = ContinuousClock.now + .seconds(5)
        while b.held == nil, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(b.held != nil)
        let steps = CallSteps()
        _ = try await CallSteps.$current.withValue(steps) { try await b.answerDialog(ok: true, text: nil) }
        #expect(steps.actionStarted, "\(steps.list.map(\.name))")
    }

    /// Commit review 2026-11-29: an answer refused because the call was already answered at its
    /// limit leaves the dialog held, its reply to WebKit still owed (else WebKit's completion
    /// handler is never called and the page waits for ever).
    // Validates: FR-491
    @Test func aRefusedAnswerLeavesTheDialogHeld() async throws {
        let b = LockedBrowser(cookies: { [] }, holdLimit: .seconds(300), presetWindow: .seconds(5))
        b.name = "ptest"
        defer { b.discard() }
        _ = try await b.open(html: "<title>Cart</title><p>Pajamas</p>", base: URL(string: "https://shop.example/")!)
        _ = try await b.run("setTimeout(function () { document.title = 'asked:' + confirm('Remove item?') }, 50); 1")
        let deadline = ContinuousClock.now + .seconds(5)
        while b.held == nil, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(b.held != nil)
        let closed = CallSteps()
        _ = closed.closeActing()
        await #expect(throws: CancellationError.self) {
            _ = try await CallSteps.$current.withValue(closed) { try await b.answerDialog(ok: true, text: nil) }
        }
        #expect(b.held != nil, "still held, for a later answer or the hold's own limit")
        #expect(try await b.answerDialog(ok: true, text: nil).title == "asked:true", "and answerable after")
    }
}

/// Commit review 2026-11-29: once a call is answered at its limit with "nothing was done", no
/// acting step of its cancelled work may start after (a real click doesn't check cancellation).
struct ActingAfterTheLimitTests {
    // Validates: FR-491
    @Test func noActingStepStartsAfterTheCallWasAnsweredAtItsLimit() async throws {
        let clock = ManualClock()
        let gate = Gate()
        let ran = Gate()
        let call = Task {
            await BrowserCapability.CallLimit.$clock.withValue(clock) {
                await BrowserCapability.bounded(.init(tool: "browser_act", action: "click")) {
                    await gate.wait()  // work that ignores cancellation, like WebKit's
                    _ = try? await CallSteps.step("real mouse and keys", acts: true) { ran.open() }
                    return .text("clicked")
                }
            }
        }
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: BrowserCapability.CallLimit.limit)
        let r = await call.value
        #expect(r.plainText.contains("hadn't started, so nothing was done"), "\(r.plainText)")
        gate.open()
        try await Task.sleep(for: .milliseconds(300))
        #expect(!ran.isOpen, "the click ran after Claude was told nothing was done")
    }
}

/// Issue #46: the answer at the limit is made from the steps as they were at the limit. The
/// limit cancels the call's work, and work that ends the moment it is cancelled ended its steps
/// before the answer read them, so a loaded Mac's answer didn't say which step was running.
struct LimitNamesTheRunningStepTests {
    // Validates: FR-491
    @Test func theAnswerNamesTheStepRunningAtTheLimitThoughItEndsAtOnce() async throws {
        for run in 1...200 {
            let clock = ManualClock()
            let steps = CallSteps()
            let call = Task {
                await CallSteps.$current.withValue(steps) {
                    await BrowserCapability.CallLimit.$clock.withValue(clock) {
                        await BrowserCapability.bounded(.init(tool: "browser_act", action: "click")) {
                            _ = try? await CallSteps.step("click script", acts: true) {
                                try await Task.sleep(for: .seconds(3600))  // ends when cancelled
                            }
                            return .text("clicked")
                        }
                    }
                }
            }
            #expect(await clock.waitForSleepers(1))
            let giveUp = ContinuousClock.now + .seconds(10)
            while steps.running().isEmpty, ContinuousClock.now < giveUp { await Task.yield() }
            clock.advance(by: BrowserCapability.CallLimit.limit)
            let text = try #require(await Deadline.first(within: .seconds(10)) { await call.value }).plainText
            #expect(text.contains("while click script was still running"), "run \(run): \(text)")
            #expect(text.contains("may already have happened"), "run \(run): \(text)")
            if !text.contains("while click script") { break }
        }
    }
}

/// Sandbox check safari-busy-tab (2026-11-29): the limit counted from when the browser's work
/// began fired at 28.8 s of the call, and the relay gave up at 30. It counts from the call's arrival.
struct LimitFromArrivalTests {
    // Validates: FR-491
    @Test func theLimitCountsFromTheCallsArrival() async throws {
        let clock = ManualClock()
        let steps = CallSteps(start: .now - .seconds(5))  // the call arrived 5 s ago
        let gate = Gate()
        let call = Task {
            await CallSteps.$current.withValue(steps) {
                await BrowserCapability.CallLimit.$clock.withValue(clock) {
                    await BrowserCapability.bounded(.init(tool: "browser_look")) {
                        await gate.wait()
                        return .text("read")
                    }
                }
            }
        }
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: BrowserCapability.CallLimit.limit - .seconds(5) + .milliseconds(100))
        let r = await Deadline.first(within: .seconds(10)) { await call.value }
        gate.open()
        #expect(r?.isError == true, "answered by 27 s of the call, 22 s after its work began")
    }
}

/// Opens once; `wait` returns once it is open, whatever cancellation says.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var isOpen: Bool { lock.withLock { opened } }

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let now: Bool = lock.withLock {
                if opened { return true }
                waiting.append(c)
                return false
            }
            if now { c.resume() }
        }
    }

    func open() {
        let all = lock.withLock {
            opened = true
            defer { waiting = [] }
            return waiting
        }
        for c in all { c.resume() }
    }
}
