import Foundation
import Security
import SystemConfiguration

/// Going back after a bad update (spec 001 FR-072e, FR-072f; ADR 0267). A version that crashes at its
/// start can't undo itself and macOS starts no app again, so the version before it does: just before an
/// update is installed, Latchkey keeps a copy of itself and starts that copy as a second process
/// (`--watch-update`, no window, no menu, no connection). It sees the new version connect and goes, or
/// puts itself back.

/// The update being installed, or the last one undone: `update.json` beside the kept copy.
struct UpdateRecord: Codable, Equatable, Sendable {
    enum Stage: String, Codable, Sendable {
        case installing
        /// The new version works, or the Owner quit it.
        case good
        /// The version before is back; `toBuild` isn't installed again.
        case undone
    }
    var from: String
    var to: String
    var toBuild: Int
    /// The installed app, and the relay it connects to (none before pairing).
    var app: String
    var relay: URL?
    var stage = Stage.installing
    var reason: String?
    /// The Owner has been told that it was undone.
    var told = false
}

/// Where the record and the copy are kept.
struct UpdateFolder: Sendable {
    var url = AppIdentity.current.supportDirectory.appending(path: "Update", directoryHint: .isDirectory)
    var recordFile: URL { url.appending(path: "update.json") }
    /// What belongs to the update to `build`: a watcher touches nothing of another update's.
    func own(_ build: Int) -> URL { url.appending(path: String(build), directoryHint: .isDirectory) }
    /// The version before that update. Not named `.app`, so macOS doesn't take it for a second Latchkey to
    /// open links with.
    func copy(_ build: Int) -> URL { own(build).appending(path: "Latchkey.previous", directoryHint: .isDirectory) }

    func read() -> UpdateRecord? {
        guard let data = try? Data(contentsOf: recordFile) else { return nil }
        return try? JSONDecoder().decode(UpdateRecord.self, from: data)
    }

    func write(_ record: UpdateRecord) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(record).write(to: recordFile, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: recordFile.path)
    }

    func removeCopy(_ build: Int) { try? FileManager.default.removeItem(at: own(build)) }

    /// The update to `build` is still to be judged.
    func watches(_ build: Int) -> UpdateRecord? {
        guard let record = read(), record.stage == .installing, record.toBuild == build else { return nil }
        return record
    }

    /// The running version `build` works (or was quit): the update stays.
    func confirm(build: Int) throws {
        guard var record = watches(build) else { return }
        record.stage = .good
        try write(record)
    }

    /// Whether `build` is a version that was undone on this Mac.
    func refuses(build: Int) -> Bool {
        guard let record = read() else { return false }
        return record.stage == .undone && record.toBuild == build
    }

    /// The undone update the Owner hasn't been told of; told once.
    func takeUndone() -> UpdateRecord? {
        guard var record = read(), record.stage == .undone, !record.told else { return nil }
        record.told = true
        try? write(record)
        return record
    }

    /// Keeps a copy of the running app and starts it as the watcher.
    func arm(app: URL, from: String, to: String, toBuild: Int, relay: URL?) throws {
        let manager = FileManager.default
        // What earlier updates left; a watcher still running for one sees the new record and ends.
        try? manager.removeItem(at: url)
        try manager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.createDirectory(at: own(toBuild), withIntermediateDirectories: true)
        try manager.copyItem(at: app, to: copy(toBuild))  // a clone on APFS: no time, no space
        try write(UpdateRecord(from: from, to: to, toBuild: toBuild, app: app.path, relay: relay))
        try startWatcher(toBuild)
    }

    /// Starts the kept copy as the watcher; one that is already watching stays the only one.
    func startWatcher(_ build: Int) throws {
        try UpdateWatcher.start(copy(build).appending(path: "Contents/MacOS/\(UpdateWatcher.program)"), folder: url)
    }

    /// Held by the one watcher of the update for as long as it runs; nil when there is one.
    func lock(_ build: Int) -> FileHandle? {
        let fd = open(own(build).appending(path: "lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}

/// What the watcher does next: decided from what it saw, apart from doing it, for the tests.
struct UpdateJudge {
    enum Step: Equatable {
        case wait
        case start
        /// The old version is started again and the watch ends: the update wasn't installed.
        case startOld
        case undo(String)
        case leave(String)
    }

    /// One look.
    struct Look {
        /// The build number of the app where it is installed; nil when none is there.
        var installed: Int?
        /// Where this update stands; nil when it is no longer the one being installed.
        var stage: UpdateRecord.Stage?
        var running: Bool
        /// The relay takes this Mac's connections.
        var relayAnswers: Bool
        /// The Owner is logged in and at the front: only then can an app be started.
        var atScreen = true
    }

    static let install: TimeInterval = 10 * 60
    static let connect: TimeInterval = 3 * 60
    static let settle: TimeInterval = 20
    /// How long Sparkle may take between ending the old version and starting the new one.
    static let replace: TimeInterval = 2 * 60
    static let starts = 3
    static let most: TimeInterval = 24 * 60 * 60

    let toBuild: Int
    private let began: TimeInterval
    private var replaced: TimeInterval?
    private var lastStart: TimeInterval = 0
    private var started = 0
    private var gone: TimeInterval?
    private var ended: TimeInterval?
    private var answering: TimeInterval?

    init(toBuild: Int, now: TimeInterval) {
        self.toBuild = toBuild
        began = now
    }

    /// `now` is in seconds the Mac was awake, so a night's sleep counts as nothing.
    mutating func next(_ look: Look, now: TimeInterval) -> Step {
        switch look.stage {
        case .installing: break
        case .good: return .leave("the new version works")
        case .undone, nil: return .leave("there is no update to watch")
        }
        if now - began > Self.most { return .leave("the relay wasn't reached for a day") }
        guard look.atScreen else {  // logged out: nothing runs, and nothing can be started
            (answering, gone, ended, lastStart) = (nil, nil, nil, now)
            return .wait
        }
        guard look.installed == toBuild else {
            if replaced == nil {
                // Sparkle gave up after it had ended the app: without this, nothing would run.
                ended = look.running ? nil : ended ?? now
                if let ended, now - ended > Self.replace { return .startOld }
                return now - began > Self.install ? .leave("the update wasn't installed") : .wait
            }
            // Moved to the Trash, or another version was installed: the Owner's doing.
            gone = gone ?? now
            return now - gone! > 60 ? .leave("the app was removed or replaced") : .wait
        }
        gone = nil
        let since = replaced ?? now
        if replaced == nil { (replaced, lastStart) = (now, now) }
        guard look.running else {
            answering = nil
            if now - lastStart < Self.settle { return .wait }  // Sparkle starts it a moment after replacing it
            if started == Self.starts { return .undo("it stopped each time it was started") }
            started += 1
            lastStart = now
            return .start
        }
        // Not connected while the relay answers this Mac: the fault is the new version's. Without that, it is
        // the network's or the relay's, and going back would help nothing.
        guard look.relayAnswers else {
            answering = nil
            return .wait
        }
        answering = answering ?? now
        guard now - max(answering!, since) >= Self.connect else { return .wait }
        return .undo("it didn't connect to the relay within 3 minutes")
    }
}

enum UpdateWatcher {
    static let argument = "--watch-update"
    static let program = "Latchkey"

    /// The folder to watch, when this process was started as the watcher.
    static func folder(_ arguments: [String]) -> UpdateFolder? {
        guard arguments.count == 3, arguments[1] == argument else { return nil }
        return UpdateFolder(url: URL(filePath: arguments[2], directoryHint: .isDirectory))
    }

    /// Starts the kept copy in a session of its own, so that it stays when this app quits. It gets this app's
    /// permissions, and any program of the Owner's can write to that folder: so nothing of it runs before
    /// macOS has said that the process itself is Latchkey.
    static func start(_ program: URL, folder: URL) throws {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)  // the app ignores SIGTERM; the watcher must not
        posix_spawnattr_setflags(
            &attributes,
            Int16(
                POSIX_SPAWN_START_SUSPENDED | POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK
                    | POSIX_SPAWN_SETSIGDEF))
        var files: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&files)
        defer { posix_spawn_file_actions_destroy(&files) }
        // Closed, 0 to 2 would be taken by the first files opened, and stray output written into them.
        for fd in Int32(0)...2 { posix_spawn_file_actions_addopen(&files, fd, "/dev/null", O_RDWR, 0) }
        var arguments: [UnsafeMutablePointer<CChar>?] =
            [program.path, argument, folder.path].map { strdup($0) } + [nil]
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        let failed = posix_spawn(&pid, program.path, &files, &attributes, &arguments, environ)
        guard failed == 0 else { throw POSIXError(POSIXErrorCode(rawValue: failed) ?? .EIO) }
        guard isLatchkey(pid) else {
            kill(pid, SIGKILL)
            var status: Int32 = 0
            waitpid(pid, &status, 0)
            throw NotLatchkey()
        }
        kill(pid, SIGCONT)
    }

    private static func isLatchkey(_ pid: pid_t) -> Bool {
        guard let text = CodeSigning.requirement(identifier: AppIdentity.current.bundleID) else { return false }
        var code: SecCode?
        var requirement: SecRequirement?
        let who = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, who, [], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess
        else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    /// The watcher process, until the new version works or this one is back.
    static func run(_ folder: UpdateFolder) async {
        guard let record = folder.read(), record.stage == .installing, let lock = folder.lock(record.toBuild) else {
            return
        }
        defer { try? lock.close() }
        let app = URL(filePath: record.app, directoryHint: .isDirectory)
        var judge = UpdateJudge(toBuild: record.toBuild, now: ProcessInfo.processInfo.systemUptime)
        var answered = false
        for round in 0... {
            // Every 20 seconds, while the new version runs: the relay notes each as a sign-in that wasn't finished.
            if build(of: app) != record.toBuild || processes(of: app).isEmpty {
                answered = false
            } else if round % 4 == 0 {
                answered = await answers(record.relay)
            }
            // The rest is read after that wait, so the verdict is about now.
            let now = folder.read()
            let look = UpdateJudge.Look(
                installed: build(of: app), stage: now?.toBuild == record.toBuild ? now?.stage : nil,
                running: !processes(of: app).isEmpty, relayAnswers: answered, atScreen: atScreen())
            switch judge.next(look, now: ProcessInfo.processInfo.systemUptime) {
            case .wait: break
            case .start: await open(app)
            case .startOld:
                Diagnostics.lifecycle.error("The update wasn't installed and nothing runs: starting the app again")
                await open(app)
                folder.removeCopy(record.toBuild)
                return
            case .leave(let why):
                Diagnostics.lifecycle.notice("Update watch ends: \(why, privacy: .public)")
                folder.removeCopy(record.toBuild)
                return
            case .undo(let why):
                await undo(record, why, app: app, folder: folder)
                return
            }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    private static func undo(_ record: UpdateRecord, _ why: String, app: URL, folder: UpdateFolder) async {
        Diagnostics.lifecycle.error("Latchkey \(record.to, privacy: .public): \(why, privacy: .public); going back")
        await stop(app)
        var record = record
        do {
            try putBack(folder.copy(record.toBuild), over: app, check: isLatchkey)
            (record.stage, record.reason) = (.undone, why)
        } catch {
            Diagnostics.lifecycle.error("Going back failed: \(error.localizedDescription, privacy: .public)")
            record.stage = .good  // nothing more to try; the next release is installed as usual
        }
        try? folder.write(record)
        folder.removeCopy(record.toBuild)
        await open(app)
    }

    struct NotLatchkey: LocalizedError {
        var errorDescription: String? { "the kept copy isn't Latchkey, signed as this one is" }
    }

    /// Puts the kept copy where the app is installed, in one step: there is never half an app there.
    static func putBack(_ copy: URL, over app: URL, check: (URL) -> Bool) throws {
        let manager = FileManager.default
        let beside = try manager.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? manager.removeItem(at: beside) }
        let ready = beside.appending(path: app.lastPathComponent, directoryHint: .isDirectory)
        try manager.copyItem(at: copy, to: ready)
        guard check(ready) else { throw NotLatchkey() }  // of what is put there, not of what was copied
        _ = try manager.replaceItemAt(app, withItemAt: ready)
    }

    /// Signed with this process's own team as Latchkey, and complete.
    static func isLatchkey(_ app: URL) -> Bool {
        guard let text = CodeSigning.requirement(identifier: AppIdentity.current.bundleID) else { return false }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess
        else { return false }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    /// The app's build number as it is on disk now (`Bundle` would remember the first one).
    static func build(of app: URL) -> Int? {
        guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
            let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return (info["CFBundleVersion"] as? String).flatMap { Int($0) }
    }

    /// The processes running the installed app's program. This process runs the copy's.
    static func processes(of app: URL) -> [pid_t] {
        let program = OwnFiles.real(app.appending(path: "Contents/MacOS/\(program)")).path  // as the kernel names it
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(max(0, Int(count))).filter { pid in
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
            return String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) == program
        }
    }

    /// Ends the installed app: 8 seconds to tell the relay and restore sleep, then at once.
    private static func stop(_ app: URL) async {
        for pid in processes(of: app) { kill(pid, SIGTERM) }
        for _ in 0..<80 where !processes(of: app).isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        for pid in processes(of: app) { kill(pid, SIGKILL) }
    }

    /// Starts the app behind whatever the Owner is using (Constitution IV).
    private static func open(_ app: URL) async {
        _ = try? await ProcessCommands.launch("/usr/bin/open", ["-g", app.path], timeout: .seconds(20))
    }

    /// The Owner's own login session is the one on the screen.
    private static func atScreen() -> Bool {
        var user: uid_t = 0
        guard let name = SCDynamicStoreCopyConsoleUser(nil, &user, nil) as String? else { return false }
        return name != "loginwindow" && user == getuid()
    }

    /// The relay takes a connection from this Mac, as far as its first message, which it sends before it asks who is
    /// there. A plain page of the relay's would say too little: some networks let pages through and no WebSocket,
    /// and there no version of Latchkey connects.
    static func answers(_ relay: URL?) async -> Bool {
        guard let relay else { return false }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let socket = session.webSocketTask(
            with: RelayConnection.agentURL(relay: relay), protocols: [RelayConnection.subprotocol])
        socket.resume()
        return await Deadline.first(within: .seconds(10)) { (try? await socket.receive()) != nil } ?? false
    }
}
