import CryptoKit
import Foundation

/// Work that outlasts the call that began it: a command, or a script in a page. An app that takes
/// tasks gets one instead of the answer that says so (ADR 0283).
final class Ongoing: Sendable, Equatable {
    /// How the work can be used meanwhile, for whoever follows the task.
    let about: String
    /// How far the work is, asked each time somebody asks about the task; nil when that isn't known.
    let now: (@MainActor @Sendable () -> String)?
    /// What of the work is there also when a stop of Latchkey cuts it off, or empty.
    let left: String
    /// Waits for the work's end, however long: what the call would have answered had it waited.
    /// Asked for once, and cancelled when nobody wants it any more.
    let result: @Sendable () async -> ToolResult
    /// Asks the work to end.
    let stop: @Sendable () async -> Void
    /// Called each time somebody asks about the task.
    let asked: @MainActor @Sendable () -> Void
    /// Takes back that the call's answer told anything, since the app gets the task in its place.
    let untold: @Sendable () async -> Void

    init(
        about: String, now: (@MainActor @Sendable () -> String)? = nil, left: String = "",
        result: @escaping @Sendable () async -> ToolResult, stop: @escaping @Sendable () async -> Void,
        asked: @escaping @MainActor @Sendable () -> Void = {}, untold: @escaping @Sendable () async -> Void = {}
    ) {
        self.about = about
        self.now = now
        self.left = left
        self.result = result
        self.stop = stop
        self.asked = asked
        self.untold = untold
    }

    static func == (a: Ongoing, b: Ongoing) -> Bool { a === b }
}

/// A task as the relay is told of it (agent-protocol.md, "Tasks").
struct WorkTask: Codable, Equatable, Sendable {
    /// In `hello`'s features: this app makes tasks of long work and answers for them.
    static let feature = "tasks"
    /// The relay asks for a task as it is now, and has one stopped; no machine may list these names.
    static let getTool = "latchkey_task_get"
    static let cancelTool = "latchkey_task_cancel"

    enum Status: String, Codable, Sendable { case working, completed, cancelled }

    var id: String
    var status: Status
    /// How it stands, for the AI or the person.
    var message: String?
    var createdAt: Date
    var updatedAt: Date
    /// When this Mac forgets it; nil while it works.
    var keptUntil: Date?

    enum CodingKeys: String, CodingKey {
        case id, status, message, createdAt = "created_at", updatedAt = "updated_at", keptUntil = "kept_until"
    }
}

/// The tasks of this Mac: work that outlasted its call, and its result until a day after its end.
/// Each is a file, sealed with the activity log's key and written before the app hears of the task,
/// so one that a stop of Latchkey cut off is still known afterwards, and says so. Without an
/// activity log there is no key, and tasks last as long as Latchkey runs.
@MainActor
final class WorkTasks {
    /// An app that was off for a night still gets the result.
    static let kept: TimeInterval = 24 * 3600
    static let folderName = "Tasks"
    static let cutOff =
        "Latchkey stopped on this Mac while this ran, which ended it. Part of it may have been done, and what it had shown by then is lost. Look at what is there before running it again."

    /// A task as its file has it.
    private struct Record: Codable {
        /// The pairing it belongs to: another one may be another account's.
        var device: String
        var tool: String
        var task: WorkTask
        var content: JSONValue?
        var isError = false
        /// What is there even if a stop of Latchkey cuts the work off.
        var left: String?
    }

    private struct Work {
        var ongoing: Ongoing
        var follow: Task<Void, Never>?
        /// The app asked to stop it.
        var stopped = false
    }

    private let directory: URL
    private let key: SymmetricKey?
    private let now: () -> Date
    /// Told of each task that ends, for the log.
    private let ended: (_ task: WorkTask, _ tool: String) -> Void
    private var records: [String: Record] = [:]
    private var working: [String: Work] = [:]

    init(
        directory: URL, key: SymmetricKey?, now: @escaping () -> Date = { Date() },
        ended: @escaping (WorkTask, String) -> Void = { _, _ in }
    ) {
        self.directory = directory
        self.key = key
        self.now = now
        self.ended = ended
        read()
    }

    /// The tools whose work goes on now.
    var workingTools: [String] { working.keys.compactMap { records[$0]?.tool } }

    /// Makes a task of the work. An error means that it couldn't be kept: the app gets the plain answer.
    func begin(device: String, tool: String, began: Date, work: Ongoing) throws -> WorkTask {
        prune()
        let id = "t" + UUID().uuidString.replacing("-", with: "").lowercased()
        let task = WorkTask(id: id, status: .working, message: work.about, createdAt: began, updatedAt: now())
        let record = Record(device: device, tool: tool, task: task, left: work.left.isEmpty ? nil : work.left)
        try save(record)
        records[id] = record
        working[id] = Work(ongoing: work)
        // Apart from the call that began it, whose steps end with its answer.
        working[id]?.follow = CallSteps.$current.withValue(nil) {
            Task { [weak self] in
                let result = await work.result()
                self?.end(id, result)
            }
        }
        return task
    }

    /// The task as it is now, with its result once it is completed, and the tool that began it.
    func get(device: String, id: String) -> (result: ToolResult, tool: String?) {
        prune()
        guard let record = records[id], record.device == device else { return (Self.unknown(id), nil) }
        var answer = Self.answer(record)
        if let ongoing = working[id]?.ongoing {
            ongoing.asked()
            if let now = ongoing.now { answer.task?.message = "\(ongoing.about) \(now())" }
        }
        return (answer, record.tool)
    }

    /// Asks the work to stop. The answer is the task as it was, never its result: that is asked for with
    /// `get`, whose answer the Owner's pause and levels hold back.
    func cancel(device: String, id: String) -> ToolResult {
        guard let record = records[id], record.device == device else { return Self.unknown(id) }
        if let work = working[id], !work.stopped {
            working[id]?.stopped = true
            Task { [weak self] in
                await work.ongoing.stop()
                work.follow?.cancel()
                self?.end(id, .text("", isError: true))
            }
        }
        var r = ToolResult(content: .array([]), isError: false)
        r.task = record.task
        return r
    }

    /// Ends every task whose tool `reason` gives a reason for, with that reason: the Owner paused
    /// the AI's access or turned its tool off, which stops the work itself elsewhere.
    func stop(_ reason: (_ tool: String) -> String?) {
        for id in working.keys {
            guard let tool = records[id]?.tool, let why = reason(tool) else { continue }
            working[id]?.follow?.cancel()
            end(id, .text(Self.with(records[id]?.left, why), isError: true))
        }
    }

    /// Latchkey quits: what goes on now ends with it.
    func quit() { stop { _ in Self.cutOff } }

    /// Notes the work's result. A result that comes after the task's end is dropped.
    private func end(_ id: String, _ result: ToolResult) {
        guard let work = working.removeValue(forKey: id), var record = records[id] else { return }
        let time = now()
        record.content = result.content
        record.isError = result.isError
        record.task.status = work.stopped ? .cancelled : .completed
        record.task.message = nil
        record.task.updatedAt = time
        record.task.keptUntil = time.addingTimeInterval(Self.kept)
        records[id] = record
        do { try save(record) } catch {
            EventLog.shared.record(
                .app,
                "The result of task \(id) couldn't be saved, so a restart would lose it: \(error.localizedDescription)",
                error: true)
        }
        ended(record.task, record.tool)
    }

    private static func answer(_ record: Record) -> ToolResult {
        var r = ToolResult(content: .array([]), isError: false)
        if record.task.status == .completed {
            r.content = record.content ?? .array([])
            r.isError = record.isError
        }
        r.task = record.task
        return r
    }

    private static func with(_ left: String?, _ why: String) -> String { left.map { "\(why) \($0)" } ?? why }

    private static func unknown(_ id: String) -> ToolResult {
        .text(
            "No task \"\(AuditComparison.clip(id))\": it is another machine's, or ended more than 24 hours ago.",
            isError: true)
    }

    /// Forgets the tasks nobody has to ask about any more.
    private func prune() {
        let time = now()
        for (id, record) in records {
            guard let until = record.task.keptUntil, until < time else { continue }
            records[id] = nil
            try? FileManager.default.removeItem(at: file(id))
        }
    }

    // MARK: files

    private func file(_ id: String) -> URL { directory.appending(path: id + ".task") }

    private func save(_ record: Record) throws {
        guard let key else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sealed = try AES.GCM.seal(
            try JSONEncoder().encode(record), using: key, authenticating: Data(record.task.id.utf8))
        try sealed.combined!.write(to: file(record.task.id), options: [.atomic])
    }

    /// The tasks an earlier run left. The ones that were still working ended with it.
    private func read() {
        guard let key else { return }
        let files =
            (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var unreadable = 0
        for url in files where url.pathExtension == "task" {
            let id = url.deletingPathExtension().lastPathComponent
            guard let data = try? Data(contentsOf: url), let box = try? AES.GCM.SealedBox(combined: data),
                let plain = try? AES.GCM.open(box, using: key, authenticating: Data(id.utf8)),
                let record = try? JSONDecoder().decode(Record.self, from: plain), record.task.id == id
            else {
                unreadable += 1
                try? FileManager.default.removeItem(at: url)
                continue
            }
            records[id] = record
            if record.task.status == .working {
                working[id] = Work(ongoing: Ongoing(about: "", result: { .text("") }, stop: {}))
                end(id, .text(Self.with(record.left, Self.cutOff), isError: true))
            }
        }
        if unreadable > 0 {
            EventLog.shared.record(
                .app, "\(unreadable) files of long work couldn't be read and were removed", error: true)
        }
        prune()
    }
}
