import Foundation
import Testing

@testable import Latchkey

/// Signed updates install only while Latchkey is idle (spec 001 FR-072b): no call running and
/// none started or ended for the quiet time, read from the running-call marks (FR-667).
struct UpdateGateTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "UpdateGate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func age(_ url: URL, by seconds: TimeInterval) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-seconds)], ofItemAtPath: url.path)
    }

    @Test func idleWhenNoCallRanSinceTheQuietTime() throws {
        let marks = try folder()
        defer { try? FileManager.default.removeItem(at: marks) }
        try age(marks, by: 11 * 60)
        #expect(UpdateGate.isIdle(marks: marks, now: Date(), quiet: 10 * 60))
    }

    @Test func notIdleWhileACallRuns() throws {
        let marks = try folder()
        defer { try? FileManager.default.removeItem(at: marks) }
        try Data("x".utf8).write(to: marks.appending(path: "call_1.call"))
        try age(marks, by: 60 * 60)
        #expect(!UpdateGate.isIdle(marks: marks, now: Date(), quiet: 10 * 60))
    }

    @Test func notIdleRightAfterACallEnded() throws {
        let marks = try folder()
        defer { try? FileManager.default.removeItem(at: marks) }
        try age(marks, by: 2 * 60)
        #expect(!UpdateGate.isIdle(marks: marks, now: Date(), quiet: 10 * 60))
    }

    @Test func otherFilesDontCountAsCalls() throws {
        let marks = try folder()
        defer { try? FileManager.default.removeItem(at: marks) }
        try Data("x".utf8).write(to: marks.appending(path: ".DS_Store"))
        try age(marks, by: 11 * 60)
        #expect(UpdateGate.isIdle(marks: marks, now: Date(), quiet: 10 * 60))
    }

    @Test func idleWhenNoCallEverRan() {
        let missing = FileManager.default.temporaryDirectory.appending(path: "UpdateGate-none-\(UUID().uuidString)")
        #expect(UpdateGate.isIdle(marks: missing, now: Date(), quiet: 10 * 60))
    }

    /// A command the AI left running has no call, and quitting for the update would stop it.
    // Validates: FR-072b
    @MainActor @Test func aRunningCommandHoldsTheUpdateBack() async throws {
        let marks = try folder()
        defer { try? FileManager.default.removeItem(at: marks) }
        try age(marks, by: 11 * 60)
        let gate = UpdateGate(marks: marks)
        #expect(await gate.ready())
        gate.commandsBusy = { _ in true }
        #expect(await gate.ready() == false)
        gate.commandsBusy = { _ in false }
        #expect(await gate.ready())
    }

    /// A page's script that goes on as a task has neither a call nor a command, and quitting would end it.
    // Validates: FR-072b
    @MainActor @Test func aGoingPageScriptHoldsTheUpdateBack() async throws {
        let marks = try folder()
        defer { try? FileManager.default.removeItem(at: marks) }
        try age(marks, by: 11 * 60)
        let tasks = WorkTasks(directory: marks.appending(path: "Tasks"), key: nil)
        let gate = UpdateGate(marks: marks)
        gate.watch(ShellJobs(), tasks)
        #expect(await gate.ready())
        let script = Ongoing(
            about: "",
            result: {
                try? await Task.sleep(for: .seconds(60)); return .text("")
            }, stop: {})
        _ = try tasks.begin(device: "d1", tool: "browser_act", began: Date(), work: script)
        #expect(await gate.ready() == false)
        tasks.quit()
        #expect(await gate.ready())
    }

    /// The Owner chose Install: it waits for a call and a command that run, for no quiet time, and not again once
    /// Sparkle was told to go on.
    // Validates: FR-072g
    @MainActor @Test func anInstallTheOwnerChoseWaitsForRunningWork() async throws {
        let marks = try folder()
        defer { try? FileManager.default.removeItem(at: marks) }
        let gate = UpdateGate(marks: marks)
        var running = 1
        var command = true
        var installed = 0
        var waiting: String?
        gate.calls = { (running, Date()) }  // a call has just ended or started: no quiet time is asked for
        gate.commandsBusy = { quiet in
            #expect(quiet == 0)
            return command
        }
        gate.waits = { waiting = $0 }
        var said: [String] = []
        gate.leave = {
            said.append("leave")
            return true
        }
        gate.stay = { said.append("stay") }
        func settled(_ done: () -> Bool) async -> Bool {
            for _ in 0..<100 where !done() { try? await Task.sleep(for: .milliseconds(50)) }
            return done()
        }
        #expect(gate.postpone({ installed += 1 }, version: "0.9.9"))
        #expect(await settled { waiting == "0.9.9" }, "the menu says so")
        running = 0
        try await Task.sleep(for: .milliseconds(1500))
        #expect(installed == 0, "the command still runs")
        #expect(!gate.installing)
        command = false
        #expect(await settled { installed == 1 })
        #expect(waiting == nil)
        #expect(gate.installing, "so the relay is told that Latchkey is back soon (FR-014d)")
        #expect(!gate.postpone({ installed += 1 }, version: "0.9.9"), "Sparkle asks again: nothing holds it now")
        #expect(said == ["leave"])
        gate.finished(failed: true)
        #expect(said == ["leave", "stay"], "not installed after all: Latchkey takes calls again")
        #expect(!gate.installing)
    }

    /// Sparkle ignores Check for Updates while it looks, downloads, or has an update waiting: the menu offered it all
    /// the same, and choosing it did nothing. fixtures/issues/check-for-updates-did-nothing
    // Validates: FR-072h
    @MainActor @Test func checkForUpdatesIsOfferedOnlyWhenItDoesSomething() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../fixtures/issues/check-for-updates-did-nothing/moments.txt")
            .standardizedFileURL
        let moments = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").filter { !$0.hasPrefix("#") }
        #expect(moments.count > 2)
        for moment in moments {
            let parts = moment.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            try #require(parts.count == 3)
            let marks = try folder()
            defer { try? FileManager.default.removeItem(at: marks) }
            let gate = UpdateGate(marks: marks)
            gate.commandsBusy = { _ in true }  // never idle
            var ready: String?
            gate.readies = { ready = $0 }
            if parts[2] != "-" { gate.hold({}, version: parts[2], build: nil) }
            let offer = UpdateOffer(
                waiting: nil, ready: ready, updatesItself: true, canCheck: parts[1] == "yes", notice: nil)
            #expect((offer == .check) == (parts[1] == "yes"), "\(parts[0])")
            #expect((offer == .install(parts[2])) == (parts[2] != "-"), "\(parts[0])")
            gate.finished(failed: false)
            #expect(ready == nil, "Sparkle is done with it: nothing is left to install")
        }
    }

    /// The Owner chose to install the update that waits for idle time: it waits for a command that runs and for no
    /// quiet time, and stays on offer until Latchkey quits.
    // Validates: FR-072h, FR-072g
    @MainActor @Test func theUpdateThatWaitsForIdleTimeCanBeInstalledNow() async throws {
        let marks = try folder()
        defer { try? FileManager.default.removeItem(at: marks) }
        let gate = UpdateGate(marks: marks)
        var command = true
        var installed = 0
        var ready: String?
        var waiting: String?
        gate.calls = { (0, Date()) }  // a call has just ended: Latchkey isn't idle
        gate.commandsBusy = { _ in command }
        gate.readies = { ready = $0 }
        gate.waits = { waiting = $0 }
        gate.hold({ installed += 1 }, version: "0.9.9", build: nil)
        #expect(ready == "0.9.9")
        gate.installReady()
        for _ in 0..<100 where waiting == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(waiting == "0.9.9")
        #expect(installed == 0, "the command still runs")
        command = false
        for _ in 0..<100 where installed == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(installed == 1)
        #expect(waiting == nil)
        gate.installReady()
        try await Task.sleep(for: .milliseconds(1500))
        #expect(installed == 1, "Latchkey is quitting for it already")
        gate.finished(failed: true)
        #expect(ready == nil)
        #expect(!gate.installing)
    }

    /// A call that came as Latchkey was about to quit left a command running: the install waits again, and calls
    /// are taken meanwhile. Sparkle gives the update up during the wait: nothing is left of it.
    // Validates: FR-072g, FR-014d
    @MainActor @Test func aCommandStartedAtTheLastMomentHoldsTheInstall() async throws {
        let marks = try folder()
        defer { try? FileManager.default.removeItem(at: marks) }
        let gate = UpdateGate(marks: marks)
        var command = false
        var said: [String] = []
        var waiting: String?
        var installed = 0
        gate.commandsBusy = { _ in command }
        gate.leave = {
            said.append("leave")
            command = true
            return true
        }
        gate.stay = { said.append("stay") }
        gate.waits = { waiting = $0 }
        #expect(gate.postpone({ installed += 1 }, version: "0.9.9"))
        for _ in 0..<100 where waiting == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(said == ["leave", "stay"])
        #expect(waiting == "0.9.9")
        gate.finished(failed: false)
        #expect(waiting == nil)
        command = false
        try await Task.sleep(for: .milliseconds(1500))
        #expect(installed == 0)
        #expect(!gate.installing)
    }

    /// A call that ended may still have its answer on the way, a screenshot over a slow network for one: quitting
    /// then would cut the answer off, so the install waits for it.
    // Validates: FR-072g, FR-014d
    @MainActor @Test func anAnswerOnItsWayHoldsTheInstall() async throws {
        let marks = try folder()
        defer { try? FileManager.default.removeItem(at: marks) }
        let gate = UpdateGate(marks: marks)
        var sent = false
        var stayed = 0
        var installed = 0
        gate.leave = { sent }
        gate.stay = { stayed += 1 }
        #expect(gate.postpone({ installed += 1 }, version: "0.9.9"))
        for _ in 0..<100 where stayed == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(stayed > 0)
        #expect(installed == 0)
        sent = true
        for _ in 0..<100 where installed == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(installed == 1)
        gate.finished(failed: true)
    }

    @Test func callsInMemoryKeepItBusy() {
        let now = Date()
        #expect(UpdateGate.isIdle(running: 0, lastChange: now.addingTimeInterval(-11 * 60), now: now, quiet: 10 * 60))
        #expect(!UpdateGate.isIdle(running: 1, lastChange: now.addingTimeInterval(-60 * 60), now: now, quiet: 10 * 60))
        #expect(!UpdateGate.isIdle(running: 0, lastChange: now.addingTimeInterval(-60), now: now, quiet: 10 * 60))
    }

    @MainActor @Test func runningCallsAreCountedWithTheirLastChange() {
        let calls = CallsInFlight(marks: nil)
        let before = calls.lastChange
        calls.begin(CallMark(callID: "c1", at: Date(), tool: "t", arguments: "{}"))
        #expect(calls.runningCount == 1)
        #expect(calls.lastChange >= before)
        _ = calls.end("c1")
        #expect(calls.runningCount == 0)
    }

    // Validates: FR-072d
    @Test func buildNumberGrowsWithTheReleaseNumber() {
        #expect(UpdateGate.buildNumber("0.8.231") == 8231)
        #expect(UpdateGate.buildNumber("1.0.0") == 1_000_000)
        #expect(UpdateGate.buildNumber("0.9.0")! > UpdateGate.buildNumber("0.8.999")!)
        #expect(UpdateGate.buildNumber("0.8.1000") == nil)
        #expect(UpdateGate.buildNumber("0.8") == nil)
    }
}

// The requirements this file's tests cite (docs/requirements/; script/process-check).
// Validates: FR-072b, FR-072g, FR-072h, FR-667
