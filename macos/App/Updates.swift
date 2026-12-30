import AppKit
import Combine
import Foundation
import Observation
import Sparkle

/// Updates (spec 001 FR-072 to FR-072h, FR-669). A build that carries Latchkey's own update key
/// (EdDSA, `SPARKLE_PUBLIC_ED_KEY`; no Developer ID needed) updates itself with Sparkle 2: it
/// checks the published feed every hour, downloads a newer release in the background without
/// showing anything (Constitution IV), and installs it only while Latchkey is idle
/// (`UpdateGate`). A build without the key looks at GitHub's releases once a day and, when a
/// newer Latchkey is out, offers its download page in the menu and in Settings (FR-669).
@MainActor
@Observable
final class Updates {
    @ObservationIgnored private let controller: SPUStandardUpdaterController?
    /// Sparkle holds its delegate weakly; this keeps it.
    @ObservationIgnored private let gate: UpdateGate
    /// A newer Latchkey on GitHub, once the daily check has found one.
    private(set) var notice: ReleaseNotice?
    /// The version the Owner chose to install, while it waits for running work (FR-072g).
    private(set) var waiting: String?
    /// The version Latchkey downloaded by itself, while it waits for idle time (FR-072h).
    private(set) var ready: String?
    /// Whether Sparkle takes a check now: it ignores one while it looks or downloads by itself.
    private var canCheck = false
    @ObservationIgnored private var canCheckWatch: AnyCancellable?
    @ObservationIgnored private var checking: Task<Void, Never>?

    init() {
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        gate = UpdateGate(
            marks: AppIdentity.current.supportDirectory.appending(
                path: CallMarks.folderName, directoryHint: .isDirectory))
        // Only the installed app: never a test run, and never a Debug build (it would replace
        // itself with the release build).
        let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        controller =
            key.isEmpty || testing || AppIdentity.current != .release
            ? nil : SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: gate, userDriverDelegate: nil)
        gate.waits = { [weak self] in self?.waiting = $0 }
        gate.readies = { [weak self] in self?.ready = $0 }
        canCheckWatch = controller?.updater.publisher(for: \.canCheckForUpdates).sink { [weak self] can in
            MainActor.assumeIsolated { self?.canCheck = can }  // Sparkle changes it on the main thread
        }
    }

    /// What the menu and Settings offer.
    var offer: UpdateOffer {
        UpdateOffer(
            waiting: waiting, ready: ready, updatesItself: controller != nil, canCheck: canCheck, notice: notice)
    }

    /// The Owner chose to install the update that waits for idle time (FR-072h).
    func installReady() { gate.installReady() }

    /// Latchkey quits for an update (FR-014d).
    var installing: Bool { gate.installing }

    /// The calls running now (FR-072b): the gate waits for them as well as for the marks on disk.
    func watchCalls(_ calls: CallsInFlight) {
        gate.calls = { [weak calls] in
            calls.map { ($0.runningCount, $0.lastChange) }
        }
    }

    /// The work the AI left going on (FR-072b): the gate waits for it too.
    func watchWork(_ jobs: ShellJobs, _ tasks: WorkTasks) { gate.watch(jobs, tasks) }

    /// Before Latchkey quits for an update, and when it doesn't quit after all (FR-014d).
    func watchQuits(leave: @escaping @MainActor () async -> Bool, stay: @escaping @MainActor () -> Void) {
        gate.leave = leave
        gate.stay = stay
    }

    /// The relay the version after an update must connect to (FR-072e).
    func watchRelay(_ relay: @escaping @MainActor () -> URL?) { gate.relay = relay }

    /// Hears when a check the Owner started begins and when Sparkle is done with it (FR-616b).
    func watchChecks(_ changed: @escaping @MainActor (Bool) -> Void) { gate.ownerChecks = changed }

    func checkForUpdates() {
        guard let controller else { return }
        // Sparkle would ignore it, and no end of it would follow. The menu offers no check then (FR-072h), but
        // may have been open since before.
        guard controller.updater.canCheckForUpdates else {
            EventLog.shared.record(.app, "A check for updates was chosen while one was under way")
            return
        }
        gate.ownerChecks?(true)
        controller.checkForUpdates(nil)
    }

    /// Starts the daily look at GitHub's releases: the installed app only, never a Debug or test
    /// build (their version isn't a release), and not when Sparkle does the job.
    func startDailyCheck(current: String) {
        guard controller == nil, checking == nil, AppIdentity.current == .release,
            ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        else { return }
        checking = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))  // not in the way of connecting at start
            while !Task.isCancelled {
                let found = await ReleaseCheck.fetch(current: current)
                if let self, let found { self.record(found) }
                try? await Task.sleep(for: .seconds(ReleaseCheck.interval))
            }
        }
    }

    private func record(_ found: ReleaseCheck.Outcome) {
        switch found {
        case .newer(let release):
            if release != notice {
                EventLog.shared.record(.app, "Latchkey \(release.version) is available")
            }
            notice = release
        case .current:
            notice = nil
        }
    }

    /// Opens the release's page in the Owner's browser (they chose Download).
    func openDownload() {
        guard let notice else { return }
        NSWorkspace.shared.open(notice.page)
    }
}

/// What the menu and Settings offer about updates. Sparkle ignores Check for Updates from the moment it looks for
/// an update by itself until that one is installed, so the check is offered only when it does something (FR-072h).
enum UpdateOffer: Equatable {
    /// The Owner chose this version; it waits for running work (FR-072g).
    case waits(String)
    /// This version is downloaded, and can be installed now.
    case install(String)
    /// Sparkle looks for an update or downloads one by itself.
    case checking
    case check
    /// A build without an update key found a newer release (FR-669).
    case download(ReleaseNotice)
    case nothing

    init(waiting: String?, ready: String?, updatesItself: Bool, canCheck: Bool, notice: ReleaseNotice?) {
        if let waiting {
            self = .waits(waiting)
        } else if let ready {
            self = .install(ready)
        } else if updatesItself {
            self = canCheck ? .check : .checking
        } else if let notice {
            self = .download(notice)
        } else {
            self = .nothing
        }
    }
}

/// Holds a downloaded update until Latchkey is idle (FR-072b; decided 2026-11-22: an install had
/// restarted Latchkey in the middle of a task), and one the Owner chose to install until nothing of the
/// AI's runs (FR-072g). Idle is: no call or command running and none started or
/// ended for 10 minutes, the same rule the Mac's install script used (`idle_verdict`). Sparkle
/// asks before installing a downloaded update on quit; the gate keeps its install block, looks
/// every minute, and installs (Sparkle quits, replaces, and starts the app again) once idle.
@MainActor
final class UpdateGate: NSObject, SPUUpdaterDelegate {
    static let quiet: TimeInterval = 10 * 60
    private let marks: URL
    /// The calls in memory: how many run and when one last started or ended.
    var calls: (@MainActor () -> (running: Int, lastChange: Date)?)?
    /// Whether a command or a task runs, or a command ended within the seconds given.
    var commandsBusy: (@MainActor (TimeInterval) async -> Bool)?
    /// Sparkle was told to install, and quits the app for it.
    private(set) var installing = false
    /// Has the relay keep new calls for the next version, and says whether every call taken before has its answer;
    /// and the opposite, when Latchkey doesn't quit.
    var leave: (@MainActor () async -> Bool)?
    var stay: (@MainActor () -> Void)?
    /// Told the version the Owner chose to install while it waits for running work, and nil when that ends.
    var waits: (@MainActor (String?) -> Void)?
    /// Told the version that is downloaded and waits for idle time, and nil when it no longer does (FR-072h).
    var readies: (@MainActor (String?) -> Void)?
    /// The log says once per update that a command holds it back.
    private var toldOfCommand = false
    var relay: (@MainActor () -> URL?)?
    /// Told true when the Owner starts a check, and false when Sparkle is done with any check (FR-616b).
    var ownerChecks: (@MainActor (Bool) -> Void)?
    /// Sparkle's way to go on: with the update that waits for idle time, and with the one about to be installed.
    private var held: (() -> Void)?
    private var install: (() -> Void)?
    private var update: (version: String, build: Int?) = ("", nil)
    private var watching: Task<Void, Never>?

    init(marks: URL) { self.marks = marks }

    /// Commands, and page scripts that go on as tasks: quitting ends both.
    func watch(_ jobs: ShellJobs, _ tasks: WorkTasks) {
        commandsBusy = { quiet in
            if await jobs.isBusy(within: quiet) { return true }
            return !tasks.workingTools.isEmpty
        }
    }

    // Sparkle calls its delegate on the main thread.
    nonisolated func updater(
        _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock: @escaping () -> Void
    ) -> Bool {
        let version = item.displayVersionString
        let build = Int(item.versionString)
        nonisolated(unsafe) let block = immediateInstallationBlock  // used on the main thread only
        MainActor.assumeIsolated { hold(block, version: version, build: build) }
        return true
    }

    /// Sparkle is about to quit Latchkey for an update: one the Owner chose to install, or the one this gate let
    /// through.
    nonisolated func updater(
        _ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        let version = item.displayVersionString
        nonisolated(unsafe) let block = installHandler  // used on the main thread only
        return MainActor.assumeIsolated { postpone(block, version: version) }
    }

    /// Whether the install waits; `block` then goes on with it. The Owner wants the update now, so it waits for
    /// what runs and for no quiet time (FR-072g).
    func postpone(_ block: @escaping () -> Void, version: String) -> Bool {
        if installing { return false }
        letGo()  // the same update, waiting by itself for idle time
        installOnceNothingRuns(block, version)
        return true
    }

    /// The Owner chose to install the update that waits for idle time. It stays held until Latchkey quits, so that it
    /// can be chosen again when nothing quit Latchkey.
    func installReady() {
        guard let held, !installing else { return }
        EventLog.shared.record(.app, "Installing Latchkey \(update.version) was chosen, without waiting for idle time")
        installOnceNothingRuns(held, update.version)
    }

    private func installOnceNothingRuns(_ block: @escaping () -> Void, _ version: String) {
        watching?.cancel()
        chosen = version
        var told = false
        watching = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if await self.nothingRuns(), !Task.isCancelled, await self.quit(for: block, version) { return }
                if !Task.isCancelled, !told {
                    told = true
                    self.waits?(version)
                    EventLog.shared.record(
                        .app, "Latchkey \(version) installs once no call, command or page script runs")
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// No update waits for idle time any more.
    private func letGo() {
        watching?.cancel()
        watching = nil
        held = nil
        readies?(nil)
    }

    /// The version the Owner chose to install, until Sparkle is done with it.
    private var chosen: String?

    /// Has calls from now on wait for the next version, and then Sparkle go on with the install, which quits the
    /// app. False when a call that had just come runs, left something running, or has its answer still on the way:
    /// Latchkey takes calls again then.
    private func quit(for block: @escaping () -> Void, _ version: String) async -> Bool {
        installing = true
        let answered = await leave?() ?? true
        guard answered, await nothingRuns(), !Task.isCancelled else {
            staysAfterAll()
            return false
        }
        watching = nil
        waits?(nil)
        install = block
        EventLog.shared.record(.app, "Installing Latchkey \(version) now that nothing runs")
        // Sparkle quits the app: never from inside a main-queue job (.claude/rules/macos.md).
        perform(#selector(goOn), with: nil, afterDelay: 0)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard let self, self.installing else { return }
            EventLog.shared.record(.app, "Latchkey \(version) wasn't installed: nothing quit Latchkey", error: true)
            self.staysAfterAll()
        }
        return true
    }

    private func staysAfterAll() {
        installing = false
        stay?()
    }

    @objc private func goOn() {
        let block = install
        install = nil
        if chosen == nil { keepThisVersion() }  // FR-072e is for the installs Latchkey does by itself
        block?()
    }

    private func nothingRuns() async -> Bool {
        if await commandsBusy?(0) == true { return false }
        return idleNow(quiet: 0)  // last, so that a call that came meanwhile counts
    }

    /// Sparkle is done: nothing new, put off, skipped, cancelled or failed, and its windows are closed.
    nonisolated func updater(
        _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?
    ) {
        let failed = error != nil
        MainActor.assumeIsolated { finished(failed: failed) }
    }

    /// An install that Sparkle gave up on waits no longer, and one that failed quits nothing.
    func finished(failed: Bool) {
        if installing, failed { staysAfterAll() }
        if !installing {
            letGo()
            if chosen != nil { waits?(nil) }
            chosen = nil
        }
        ownerChecks?(false)
    }

    /// A version that was undone on this Mac isn't installed again; the next one is (FR-072e).
    nonisolated func updater(
        _ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem, updateCheck: SPUUpdateCheck
    ) throws {
        if let build = Int(updateItem.versionString), UpdateFolder().refuses(build: build) {
            throw Undone(version: updateItem.displayVersionString)
        }
    }

    struct Undone: LocalizedError {
        let version: String
        var errorDescription: String? {
            "Latchkey \(version) didn’t work on this Mac, so Latchkey went back to the version before it. The next version will be installed."
        }
    }

    /// Keeps Sparkle's way to go on with an update it downloaded by itself until Latchkey is idle.
    func hold(_ block: @escaping () -> Void, version: String, build: Int?) {
        update = (version, build)
        held = block
        readies?(version)
        guard watching == nil else { return }
        toldOfCommand = false
        EventLog.shared.record(
            .app, "Latchkey \(version) is downloaded; it installs once Latchkey is idle, or when chosen in the menu")
        watching = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if await self.ready(), !Task.isCancelled, let block = self.held, await self.quit(for: block, version) {
                    return
                }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// Keeps this version, which watches the new one and comes back when that doesn't work (FR-072e).
    private func keepThisVersion() {
        guard let build = update.build else { return }
        do {
            try UpdateFolder().arm(
                app: Bundle.main.bundleURL, from: AppModel.version, to: update.version, toBuild: build, relay: relay?())
            EventLog.shared.record(
                .app, "Kept Latchkey \(AppModel.version) to come back if \(update.version) doesn't work")
        } catch {
            // The update may be what repairs this, so it is installed all the same.
            EventLog.shared.record(
                .app, "Couldn't keep this version before the update: \(error.localizedDescription)", error: true)
        }
    }

    /// Idle, and no command of the AI's runs or has just ended.
    func ready() async -> Bool {
        guard idleNow(quiet: Self.quiet) else { return false }
        guard await commandsBusy?(Self.quiet) == true else { return true }
        if !toldOfCommand {
            toldOfCommand = true
            EventLog.shared.record(
                .app, "The update waits for a command that runs or has just ended, or for a page script")
        }
        return false
    }

    /// Idle by both the marks on disk and the calls in memory (marks exist only while the
    /// activity log is open, so the disk alone could say idle while a call runs).
    private func idleNow(quiet: TimeInterval) -> Bool {
        let now = Date()
        guard Self.isIdle(marks: marks, now: now, quiet: quiet) else { return false }
        guard let state = calls?() else { return calls == nil }
        return Self.isIdle(running: state.running, lastChange: state.lastChange, now: now, quiet: quiet)
    }

    /// Whether the calls in memory leave Latchkey idle: none running and none started or ended
    /// for `quiet`.
    nonisolated static func isIdle(running: Int, lastChange: Date, now: Date, quiet: TimeInterval) -> Bool {
        // Without a quiet time the clock doesn't matter: one set back would hold the update for as long.
        running == 0 && (quiet <= 0 || now.timeIntervalSince(lastChange) >= quiet)
    }

    /// Whether Latchkey is idle: no running-call mark in `marks`, and the folder (whose change
    /// time is when a call last started or ended) unchanged for `quiet`. No folder: no call ever
    /// ran, so idle.
    nonisolated static func isIdle(marks: URL, now: Date, quiet: TimeInterval) -> Bool {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: marks.path) else { return true }
        if names.contains(where: { $0.hasSuffix(".call") }) { return false }
        if quiet <= 0 { return true }
        guard let changed = (try? manager.attributesOfItem(atPath: marks.path))?[.modificationDate] as? Date
        else { return true }
        return now.timeIntervalSince(changed) >= quiet
    }

    /// The build number Sparkle compares (CFBundleVersion) for release `x.y.z`: x·1,000,000 +
    /// y·1,000 + z, so it grows with every release; nil for anything else. Kept in step with
    /// `macos/scripts/package.sh`.
    nonisolated static func buildNumber(_ version: String) -> Int? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, let x = parts[0], let y = parts[1], let z = parts[2],
            x >= 0, (0..<1000).contains(y), (0..<1000).contains(z)
        else { return nil }
        return x * 1_000_000 + y * 1000 + z
    }
}

/// A newer release of the Mac app on GitHub.
struct ReleaseNotice: Equatable, Sendable {
    let version: String
    let page: URL
}

/// Reading GitHub's list of releases (FR-669). The list holds the Linux program's releases too;
/// only `mac-<x.y.z>` tags count. The page opened is built from the tag, never taken from the
/// answer, so a bad answer can't send the Owner elsewhere.
enum ReleaseCheck {
    static let repository = "tonimelisma/latchkey"
    static let feed = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=50")!
    static let interval: TimeInterval = 24 * 60 * 60
    static let prefix = "mac-"

    enum Outcome: Equatable, Sendable {
        case newer(ReleaseNotice)
        case current
    }

    private struct Release: Decodable {
        let tag: String
        let draft: Bool?
        let prerelease: Bool?
        enum CodingKeys: String, CodingKey {
            case tag = "tag_name"
            case draft, prerelease
        }
    }

    /// The newest release above `current`, or nil when there's none or the answer can't be read.
    static func notice(from data: Data, current: String) -> ReleaseNotice? {
        guard let releases = try? JSONDecoder().decode([Release].self, from: data) else { return nil }
        let versions = releases.compactMap { release -> String? in
            guard release.draft != true, release.prerelease != true, release.tag.hasPrefix(prefix)
            else { return nil }
            let version = String(release.tag.dropFirst(prefix.count))
            return numbers(version) == nil ? nil : version
        }
        guard let newest = versions.max(by: { isNewer($1, than: $0) }), isNewer(newest, than: current),
            let page = URL(string: "https://github.com/\(repository)/releases/tag/\(prefix)\(newest)")
        else { return nil }
        return ReleaseNotice(version: newest, page: page)
    }

    /// Whether version `a` is above `b`, comparing numbers part by part (missing parts are 0).
    /// False when either isn't a version.
    static func isNewer(_ a: String, than b: String) -> Bool {
        guard let x = numbers(a), let y = numbers(b) else { return false }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0
            let r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    private static func numbers(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        return parts.compactMap { $0 }
    }

    /// One look at GitHub: nil when it can't be reached or read (the next day tries again).
    /// No cookies or stored credentials go with it.
    static func fetch(current: String) async -> Outcome? {
        var request = URLRequest(url: feed, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Latchkey/\(current)", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
            (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        if let release = notice(from: data, current: current) { return .newer(release) }
        // A readable list with nothing newer is "current"; an unreadable one tells nothing.
        return (try? JSONSerialization.jsonObject(with: data)) is [Any] ? .current : nil
    }
}
