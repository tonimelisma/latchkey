import Foundation
import Testing

@testable import Latchkey

/// Going back after a bad update.
// Validates: FR-072e, FR-072f
struct UpdateWatchTests {
    private typealias Look = UpdateJudge.Look
    private let old = 8_001, new = 8_002

    /// Looks every 5 seconds from `from` until something else than waiting comes, or `until`.
    private func run(
        _ judge: inout UpdateJudge, from: TimeInterval, until: TimeInterval, _ look: (TimeInterval) -> UpdateJudge.Look
    ) -> (step: UpdateJudge.Step, at: TimeInterval) {
        var now = from
        while now < until {
            let step = judge.next(look(now), now: now)
            if step != .wait { return (step, now) }
            now += 5
        }
        return (.wait, now)
    }

    @Test func aVersionThatConnectsStays() {
        var judge = UpdateJudge(toBuild: new, now: 0)
        let end = run(&judge, from: 0, until: 600) {
            Look(
                installed: $0 < 10 ? old : new, stage: $0 < 40 ? .installing : .good, running: $0 > 12,
                relayAnswers: true)
        }
        #expect(end.step == .leave("the new version works"))
    }

    @Test func aVersionThatStopsIsStartedThreeTimesThenUndone() {
        var judge = UpdateJudge(toBuild: new, now: 0)
        var starts = 0
        var now: TimeInterval = 0
        while now < 600 {
            let step = judge.next(
                Look(installed: new, stage: .installing, running: false, relayAnswers: true), now: now)
            if step == .start { starts += 1 }
            if case .undo = step { break }
            now += 5
        }
        #expect(starts == 3)
        #expect(now < 120)
    }

    @Test func aVersionThatDoesntConnectIsUndoneAfterThreeMinutes() {
        var judge = UpdateJudge(toBuild: new, now: 0)
        let end = run(&judge, from: 0, until: 900) { _ in
            Look(installed: new, stage: .installing, running: true, relayAnswers: true)
        }
        #expect(end.step == .undo("it didn't connect to the relay within 3 minutes"))
        #expect(end.at == 180)
    }

    @Test func aMacWithoutNetworkKeepsTheNewVersion() {
        var judge = UpdateJudge(toBuild: new, now: 0)
        let away = run(&judge, from: 0, until: 7200) { _ in
            Look(installed: new, stage: .installing, running: true, relayAnswers: false)
        }
        #expect(away.step == .wait)
        // The network is back: the version gets its 3 minutes from then.
        let back = run(&judge, from: 7200, until: 9000) { _ in
            Look(installed: new, stage: .installing, running: true, relayAnswers: true)
        }
        #expect(back.at == 7380)
    }

    @Test func whatTheOwnerDidIsLeftAlone() {
        var never = UpdateJudge(toBuild: new, now: 0)
        #expect(
            run(&never, from: 0, until: 3600) { _ in
                Look(installed: old, stage: .installing, running: true, relayAnswers: true)
            }
            .step == .leave("the update wasn't installed"))
        var trashed = UpdateJudge(toBuild: new, now: 0)
        #expect(
            run(&trashed, from: 0, until: 3600) {
                Look(installed: $0 < 20 ? new : nil, stage: .installing, running: $0 < 20, relayAnswers: true)
            }.step == .leave("the app was removed or replaced"))
        var uninstalled = UpdateJudge(toBuild: new, now: 0)
        #expect(
            uninstalled.next(Look(installed: new, stage: nil, running: true, relayAnswers: true), now: 5)
                == .leave("there is no update to watch"))
    }

    @Test func anUpdateThatWasntInstalledLeavesTheAppRunning() {
        var judge = UpdateJudge(toBuild: new, now: 0)
        let end = run(&judge, from: 0, until: 900) {
            Look(installed: old, stage: .installing, running: $0 < 10, relayAnswers: true)
        }
        #expect(end.step == .startOld)
        #expect(end.at < 180)
    }

    @Test func nothingIsJudgedWhileTheOwnerIsLoggedOut() {
        var judge = UpdateJudge(toBuild: new, now: 0)
        let out = run(&judge, from: 0, until: 3600) {
            Look(installed: new, stage: .installing, running: $0 < 20, relayAnswers: true, atScreen: $0 < 20)
        }
        #expect(out.step == .wait)
        // Logged in again: the login item gets its time to start.
        #expect(
            judge.next(Look(installed: new, stage: .installing, running: false, relayAnswers: true), now: 3605) == .wait
        )
    }

    @Test func anUpdateHasOneWatcherAndTouchesOnlyItsOwn() throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = UpdateFolder(url: root.appending(path: "Update"))
        for build in [old, new] {
            try FileManager.default.createDirectory(at: folder.own(build), withIntermediateDirectories: true)
        }
        let first = try #require(folder.lock(new))
        #expect(folder.lock(new) == nil)
        #expect(folder.lock(old) != nil)
        folder.removeCopy(old)
        #expect(FileManager.default.fileExists(atPath: folder.own(new).path))
        // A program being started has a copy of every open file until it runs, and the copy holds the lock too.
        let copy = dup(first.fileDescriptor)
        defer { close(copy) }
        UpdateFolder.release(first)
        #expect(folder.lock(new) != nil)
    }

    @Test func aRelayAnswersWhenItTakesAConnection() async throws {
        #expect(await UpdateWatcher.answers(nil) == false)
        #expect(await UpdateWatcher.answers(URL(string: "http://127.0.0.1:9")) == false)
        let relay = try LoopbackRelay(heartbeat: 1)
        defer { relay.stop() }
        #expect(await UpdateWatcher.answers(try relay.start()) == true)
    }

    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "UpdateWatch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func app(_ build: Int, at url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleVersion": String(build)], format: .xml, options: 0)
        try info.write(to: url.appending(path: "Contents/Info.plist"))
    }

    @Test func theRecordIsConfirmedOrUndoneOnce() throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = UpdateFolder(url: root.appending(path: "Update"))
        #expect(folder.read() == nil)
        #expect(!folder.refuses(build: new))
        try folder.write(UpdateRecord(from: "0.8.1", to: "0.8.2", toBuild: new, app: "/x"))
        try folder.confirm(build: old)
        #expect(folder.read()?.stage == .installing)
        try folder.confirm(build: new)
        #expect(folder.read()?.stage == .good)
        try folder.write(
            UpdateRecord(from: "0.8.1", to: "0.8.2", toBuild: new, app: "/x", stage: .undone, reason: "why"))
        try folder.confirm(build: new)
        #expect(folder.refuses(build: new))
        #expect(!folder.refuses(build: new + 1))
        #expect(folder.takeUndone()?.reason == "why")
        #expect(folder.takeUndone() == nil)
        #expect(folder.refuses(build: new))
    }

    @Test func onlyLatchkeyItselfIsPutBack() throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let installed = root.appending(path: "Latchkey.app"), copy = root.appending(path: "Latchkey.previous")
        try app(new, at: installed)
        try app(old, at: copy)
        #expect(!UpdateWatcher.isLatchkey(copy))
        #expect(throws: UpdateWatcher.NotLatchkey.self) {
            try UpdateWatcher.putBack(copy, over: installed, check: UpdateWatcher.isLatchkey)
        }
        #expect(UpdateWatcher.build(of: installed) == new)
        try UpdateWatcher.putBack(copy, over: installed) { _ in true }
        #expect(UpdateWatcher.build(of: installed) == old)
    }

    /// The kernel names a program by its real path, and the temporary folder is reached through a link.
    @Test func theRunningAppIsFoundByItsRealPath() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "Latchkey.app"), program = app.appending(path: "Contents/MacOS/Latchkey")
        try self.app(new, at: app)
        try FileManager.default.copyItem(at: URL(filePath: "/bin/sleep"), to: program)
        #expect(UpdateWatcher.processes(of: app).isEmpty)
        let running = Process()
        running.executableURL = program
        running.arguments = ["60"]
        try running.run()
        defer { running.terminate() }
        #expect(UpdateWatcher.processes(of: app) == [running.processIdentifier])
    }

    /// Another program's file in Latchkey's folder never runs with Latchkey's permissions.
    @Test func onlyLatchkeyIsStartedAsTheWatcher() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let program = root.appending(path: "Latchkey"), mark = root.appending(path: "ran")
        try "#!/bin/sh\ntouch '\(mark.path)'\n".write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        // A build without a team starts nothing; in a signed one macOS ends the process before it runs.
        try? UpdateWatcher.start(program, folder: root)
        try await Task.sleep(for: .milliseconds(500))
        #expect(!FileManager.default.fileExists(atPath: mark.path))
    }

    @Test func onlyItsOwnArgumentMakesAProcessTheWatcher() {
        #expect(UpdateWatcher.folder(["Latchkey"]) == nil)
        #expect(UpdateWatcher.folder(["Latchkey", "-NSDocumentRevisionsDebugMode", "YES"]) == nil)
        #expect(UpdateWatcher.folder(["Latchkey", "--watch-update", "/tmp/x"])?.url.path == "/tmp/x")
    }
}

/// The end of a long command is told to the Owner.
// Validates: FR-340, FR-1037
struct CommandFinishedTests {
    @Test func theNotificationSaysWhichCommandAndHowItEnded() {
        let good = CommandFinished(command: "make world\nmake clean", seconds: 754, exit: 0)
        #expect(good.command == "make world…")
        #expect(good.told(machine: nil).title == "Command finished")
        #expect(
            good.told(machine: nil).body == "After 13 minutes: make world…"
                || good.told(machine: nil).body == "After 12 minutes: make world…")
        let bad = CommandFinished(command: String(repeating: "x", count: 500), seconds: 7260, exit: 2)
        #expect(bad.command.count == 200)
        #expect(bad.told(machine: "homeserver").title == "Command ended with an error on homeserver")
        #expect(bad.told(machine: "homeserver").body.hasPrefix("After 2 hours, 1 minute, exit status 2: xxx"))
    }

    @Test func onlyALongCommandThatEndedByItselfIsTold() async throws {
        let told = Locked<[CommandFinished]>([])
        let quick = Locked<[CommandFinished]>([])
        var usual = ShellSetup.testing()
        usual.finished = { m in quick.mutate { $0.append(m) } }
        _ = try await ShellJobs(setup: usual).run("true", folder: nil, wait: .seconds(10))
        var setup = ShellSetup.testing()
        setup.long = 1
        setup.finished = { m in told.mutate { $0.append(m) } }
        let jobs = ShellJobs(setup: setup)
        _ = try await jobs.run("sleep 1.5; exit 3", folder: nil, wait: .seconds(10))
        for _ in 0..<50 where told.value.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(told.value.map(\.exit) == [3])
        #expect(quick.value.isEmpty)
        _ = try await jobs.run("sleep 60", folder: nil, wait: .seconds(2))
        await jobs.stopAll()
        try await Task.sleep(for: .milliseconds(500))
        #expect(told.value.count == 1)
    }
}
