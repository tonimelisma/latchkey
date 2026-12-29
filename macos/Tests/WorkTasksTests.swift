import CryptoKit
import Foundation
import Testing

@testable import Latchkey

/// Long work as tasks (ADR 0283): the store, and commands as tasks. Scripts: `ScriptTaskTests`.
@MainActor @Suite struct WorkTasksTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "tasks-\(UUID().uuidString)")
    let key = SymmetricKey(size: .bits256)

    /// Work that ends when told to.
    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var opened = false
        private var stops = 0
        func open() { lock.withLock { opened = true } }
        var isOpen: Bool { lock.withLock { opened } }
        var stopped: Int { lock.withLock { stops } }

        func work(_ said: String) -> Ongoing {
            Ongoing(
                about: "It goes on.",
                result: {
                    while !self.isOpen, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
                    return .text(said)
                },
                stop: {
                    self.lock.withLock { self.stops += 1 }
                    self.open()
                })
        }
    }

    func ended(_ tasks: WorkTasks, _ id: String, device: String = "d1") async throws -> ToolResult {
        for _ in 0..<6000 {
            let r = tasks.get(device: device, id: id).result
            if r.task?.status != .working { return r }
            try await Task.sleep(for: .milliseconds(10))
        }
        return tasks.get(device: device, id: id).result
    }

    // Validates: FR-1076, FR-1079
    @Test func aResultIsKeptForADayAlsoAcrossARestart() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var time = Date(timeIntervalSince1970: 1_800_000_000)
        let tasks = WorkTasks(directory: folder, key: key, now: { time })
        let gate = Gate()
        let task = try tasks.begin(device: "d1", tool: "shell_run", began: time, work: gate.work("all built"))
        #expect(task.status == .working && task.message == "It goes on." && task.keptUntil == nil)
        #expect(tasks.workingTools == ["shell_run"])
        #expect(tasks.get(device: "d1", id: task.id).result.plainText.isEmpty)
        gate.open()
        let done = try await ended(tasks, task.id)
        #expect(done.task?.status == .completed && done.plainText == "all built" && !done.isError)
        #expect(tasks.workingTools.isEmpty)
        #expect(tasks.cancel(device: "d1", id: task.id).plainText.isEmpty, "only get gives a result")

        time += WorkTasks.kept - 60
        let later = WorkTasks(directory: folder, key: key, now: { time })
        #expect(later.get(device: "d1", id: task.id).result.plainText == "all built")
        #expect(later.get(device: "d2", id: task.id).result.task == nil, "another pairing's")
        time += 120
        #expect(later.get(device: "d1", id: task.id).result.task == nil, "forgotten")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @MainActor final class Far { var said = "1 of 3" }

    // Validates: FR-1082, FR-1080
    @Test func aTaskSaysHowFarItIsAndWhatAStopLeft() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let tasks = WorkTasks(directory: folder, key: key)
        let far = Far()
        let work = Ongoing(
            about: "It goes on.", now: { far.said }, left: "It is in births.jsonl.",
            result: {
                try? await Task.sleep(for: .seconds(60))
                return .text("")
            }, stop: {})
        let task = try tasks.begin(device: "d1", tool: "browser_act", began: Date(), work: work)
        #expect(tasks.get(device: "d1", id: task.id).result.task?.message == "It goes on. 1 of 3")
        far.said = "2 of 3"
        #expect(tasks.get(device: "d1", id: task.id).result.task?.message == "It goes on. 2 of 3")
        let restarted = WorkTasks(directory: folder, key: key).get(device: "d1", id: task.id).result
        #expect(restarted.isError && restarted.plainText.hasSuffix("It is in births.jsonl."), "\(restarted.plainText)")
        tasks.quit()
        #expect(tasks.get(device: "d1", id: task.id).result.plainText.hasSuffix("It is in births.jsonl."))
    }

    /// What a command showed can be private, so it is on disk only as the activity log is: sealed.
    // Validates: FR-1079
    @Test func theFilesAreSealed() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let tasks = WorkTasks(directory: folder, key: key)
        let gate = Gate()
        gate.open()
        let task = try tasks.begin(device: "d1", tool: "shell_run", began: Date(), work: gate.work("sesame"))
        _ = try await ended(tasks, task.id)
        let file = try Data(contentsOf: folder.appending(path: task.id + ".task"))
        #expect(file.range(of: Data("sesame".utf8)) == nil && file.range(of: Data("shell_run".utf8)) == nil)
        let other = WorkTasks(directory: folder, key: SymmetricKey(size: .bits256))
        #expect(other.get(device: "d1", id: task.id).result.task == nil, "another log's key opens nothing")
    }

    // Validates: FR-1080
    @Test func aTaskThatAStopCutOffSaysSo() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let tasks = WorkTasks(directory: folder, key: key)
        let crashed = try tasks.begin(device: "d1", tool: "shell_run", began: Date(), work: Gate().work("never"))
        let after = WorkTasks(directory: folder, key: key).get(device: "d1", id: crashed.id).result
        #expect(after.task?.status == .completed && after.isError)
        #expect(after.plainText.contains("Latchkey stopped on this Mac while this ran"))

        tasks.quit()
        let quit = tasks.get(device: "d1", id: crashed.id).result
        #expect(quit.isError && quit.plainText == WorkTasks.cutOff)
    }

    // Validates: FR-1078
    @Test func aStoppedTaskEnds() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var told: [String] = []
        let tasks = WorkTasks(directory: folder, key: key, ended: { told.append("\($1) \($0.status.rawValue)") })
        let gate = Gate()
        let task = try tasks.begin(device: "d1", tool: "shell_run", began: Date(), work: gate.work("half"))
        #expect(tasks.cancel(device: "d2", id: task.id).task == nil && gate.stopped == 0)
        #expect(tasks.cancel(device: "d1", id: task.id).task != nil)
        let r = try await ended(tasks, task.id)
        #expect(r.task?.status == .cancelled && r.plainText.isEmpty)
        #expect(gate.stopped == 1 && told == ["shell_run cancelled"])
        #expect(tasks.cancel(device: "d1", id: task.id).task != nil, "again changes nothing")
        #expect(gate.stopped == 1)
    }

    /// The Owner paused the AI's access or turned the tool off: the task ends with that reason.
    // Validates: FR-1081
    @Test func whatTheOwnerStopsSaysWhy() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let tasks = WorkTasks(directory: folder, key: key)
        let shell = try tasks.begin(device: "d1", tool: "shell_run", began: Date(), work: Gate().work("x"))
        let script = try tasks.begin(device: "d1", tool: "browser_act", began: Date(), work: Gate().work("x"))
        tasks.stop { $0 == "shell_run" ? "Shell was turned off." : nil }
        let r = tasks.get(device: "d1", id: shell.id).result
        #expect(r.task?.status == .completed && r.isError && r.plainText == "Shell was turned off.")
        #expect(tasks.get(device: "d1", id: script.id).result.task?.status == .working)
        tasks.quit()
    }

    /// The relay's own names for asking about tasks can't be a tool of this Mac's.
    // Validates: FR-1078
    @Test func theNamesAreReserved() {
        for name in [WorkTask.getTool, WorkTask.cancelTool] {
            let tool = Tool.make(name, title: "x", description: "x", readOnly: true)
            #expect(throws: ProtocolError.self) { try AgentMessage.validate(tools: [tool]) }
        }
    }

    // MARK: commands

    func run(_ jobs: ShellJobs, _ command: String, wait: Double = 1) async throws -> ToolResult {
        let entry = try #require(ShellCapability.tools(jobs: jobs).first { $0.tool.name == "shell_run" })
        return await entry.handler(.object(["command": .string(command), "wait": .number(wait)]))
    }

    /// A command that outlasts its call goes on, and its result has all it showed, also what an
    /// answer on the way told.
    // Validates: FR-1076, FR-1077
    @Test func aLongCommandGoesOnAsATask() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let jobs = ShellJobs()
        // On a busy Mac even an echo can take seconds, so nothing here counts on a short time.
        #expect(try await run(jobs, "echo quick", wait: 60).goes == nil)
        let r = try await run(jobs, "echo first; read -r go; echo last; exit 3")
        let goes = try #require(r.goes)
        let job = try #require(await jobs.list().first { !$0.finished }?.job)
        var told = r.plainText
        for _ in 0..<1200 where !told.contains("first") {
            told += try await jobs.check(job, wait: .milliseconds(50)).output
        }
        #expect(told.contains("first"))
        let tasks = WorkTasks(directory: folder, key: key)
        let task = try tasks.begin(device: "d1", tool: "shell_run", began: Date(), work: goes)
        try await jobs.send(job, text: "go", enter: true)
        let done = try await ended(tasks, task.id)
        #expect(done.task?.status == .completed)
        #expect(done.plainText.contains("first") && done.plainText.contains("last"), "\(done.plainText)")
        #expect(done.plainText.contains("exit status 3"))
    }

    // Validates: FR-1078
    @Test func stoppingACommandsTaskStopsTheCommand() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let jobs = ShellJobs()
        let goes = try #require(try await run(jobs, "sleep 100").goes)
        let tasks = WorkTasks(directory: folder, key: key)
        let task = try tasks.begin(device: "d1", tool: "shell_run", began: Date(), work: goes)
        _ = tasks.cancel(device: "d1", id: task.id)
        #expect(try await ended(tasks, task.id).task?.status == .cancelled)
        #expect(await jobs.list().allSatisfy(\.finished))
    }

    /// An AI that came back after a while found its finished command forgotten: it was kept for 10 minutes.
    // Validates: FR-303a
    @Test func aFinishedCommandIsKeptForADay() async throws {
        let jobs = ShellJobs()
        let job = try await jobs.run("echo built", folder: nil, wait: .seconds(10)).job
        await jobs.tidy(now: Date().addingTimeInterval(11 * 60))
        #expect(await jobs.list().map(\.job) == [job], "after 11 minutes")
        await jobs.tidy(now: Date().addingTimeInterval(ShellJobs.keptFor + 60))
        #expect(await jobs.list().isEmpty, "after a day")
    }

    /// An id from before a restart was another command's after it, since they began again at job1.
    // Validates: FR-303a
    @Test func aCommandsNumberIsNeverUsedAgain() async throws {
        let name = "jobs-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        func start() -> ShellJobs {
            var setup = ShellSetup.testing()
            setup.numbers = JobNumbers(defaults: defaults)
            return ShellJobs(setup: setup)
        }
        let before = start()
        let first = try await before.run("true", folder: nil, wait: .seconds(10)).job
        let second = try await before.run("true", folder: nil, wait: .seconds(10)).job
        let after = try await start().run("true", folder: nil, wait: .seconds(10)).job
        #expect(Set([first, second, after]).count == 3)
    }
}
