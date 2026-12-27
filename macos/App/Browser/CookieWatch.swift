import Foundation
import WebKit

/// What Claude's pages in Latchkey's own browser did with sign-ins, for Latchkey's log (spec 005
/// FR-453, FR-454; a shop can sign Safari out after Claude's page used a copy of its
/// cookies, and only this says what that page did). Each copy of Safari's cookies is one
/// line: the site, how many were set, the sign-in cookies among them, and how long before Safari
/// had last written its cookie file (a copy is only as new as that file). Each time a site
/// replaces, removes, or adds a sign-in cookie in the shared store, one line per site, and a
/// site's changes in a row merged into one line (`Bursts`). Names and times only: a value is never
/// logged (FR-421).
@MainActor
final class CookieWatch: NSObject, WKHTTPCookieStoreObserver {
    /// The sign-in cookies the store holds, as last seen: pure, so tests check it without WebKit.
    struct Seen {
        struct Entry {
            var value: String
            /// Still the value taken from Safari (not one the site set since).
            var fromSafari: Bool
        }

        /// One site's changes: replaced and removed (Safari's or the site's own), new.
        struct Told {
            var replacedSafari: [String] = [], replaced: [String] = []
            var removedSafari: [String] = [], removed: [String] = []
            var new: [String] = []
        }

        private(set) var held: [String: Entry] = [:]

        /// The same cookie whatever form its domain takes (".a.example" or "a.example").
        static func key(_ c: HTTPCookie) -> String { "\(site(c.domain))\t\(c.path)\t\(c.name)" }
        static func site(_ domain: String) -> String {
            domain.hasPrefix(".") ? String(domain.dropFirst()).lowercased() : domain.lowercased()
        }

        mutating func note(_ cookies: [HTTPCookie], fromSafari: Bool) {
            for c in cookies where CookieWatch.isSignIn(name: c.name, httpOnly: c.isHTTPOnly) {
                held[Self.key(c)] = Entry(value: c.value, fromSafari: fromSafari)
            }
        }

        /// The changes since last seen, one line per site, and `now` remembered.
        mutating func changes(now: [HTTPCookie]) -> [String] {
            let told = told(now: now)
            return told.keys.sorted().map { CookieWatch.line(site: $0, told[$0]!) }
        }

        /// The changes since last seen, by site, and `now` remembered.
        mutating func told(now: [HTTPCookie]) -> [String: Told] {
            var current: [String: (site: String, name: String, value: String)] = [:]
            for c in now where CookieWatch.isSignIn(name: c.name, httpOnly: c.isHTTPOnly) {
                current[Self.key(c)] = (Self.site(c.domain), c.name, c.value)
            }
            var told: [String: Told] = [:]
            func add(_ site: String, _ change: (inout Told) -> Void) { change(&told[site, default: Told()]) }
            var next: [String: Entry] = [:]
            for (key, was) in held {
                let parts = key.split(separator: "\t", omittingEmptySubsequences: false)
                let site = String(parts.first ?? ""), name = String(parts.last ?? "")
                guard let now = current[key] else {
                    add(site) { was.fromSafari ? $0.removedSafari.append(name) : $0.removed.append(name) }
                    continue
                }
                if now.value == was.value {
                    next[key] = was
                } else {
                    add(site) { was.fromSafari ? $0.replacedSafari.append(name) : $0.replaced.append(name) }
                    next[key] = Entry(value: now.value, fromSafari: false)
                }
            }
            for (key, now) in current where held[key] == nil {
                add(now.site) { $0.new.append(now.name) }
                next[key] = Entry(value: now.value, fromSafari: false)
            }
            held = next
            return told
        }
    }

    /// One site's line: what changed, by name only; for repeats, how many and from when to when.
    nonisolated static func line(
        site: String, _ t: Seen.Told, count: Int = 1, first: Date? = nil, last: Date? = nil
    ) -> String {
        var parts: [String] = []
        // At most 12 names each: a page's scripts may set cookies named for a token, any number.
        func names(_ n: [String]) -> String {
            let all = Set(n).sorted()
            return all.prefix(12).joined(separator: ", ") + (all.count > 12 ? ", and \(all.count - 12) more" : "")
        }
        if !t.replacedSafari.isEmpty { parts.append("replaced Safari's \(names(t.replacedSafari))") }
        if !t.replaced.isEmpty { parts.append("replaced \(names(t.replaced))") }
        if !t.removedSafari.isEmpty { parts.append("removed Safari's \(names(t.removedSafari))") }
        if !t.removed.isEmpty { parts.append("removed \(names(t.removed))") }
        if !t.new.isEmpty { parts.append("new: \(names(t.new))") }
        var when = ""
        if count > 1, let first, let last {
            when = " \(count) times from \(clock.string(from: first)) to \(clock.string(from: last)) UTC"
        }
        return "\(site) changed sign-in cookies in your AI's pages\(when): " + parts.joined(separator: "; ")
    }

    nonisolated(unsafe) private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    /// One site's changes in a row, as one line (2026-11-29: a site changed its sign-in cookies
    /// about 30 times in a minute, and its lines crowded every other line out of a problem
    /// report's log and of latchkey_log). A site's line is written once the site has made no
    /// change for `quiet`, `longest` after its first change at the latest, and whenever the log is
    /// about to be read (`write`): a report or latchkey_log gets it at once. Pure, so tests give
    /// the times.
    struct Bursts {
        static let quiet: TimeInterval = 10
        static let longest: TimeInterval = 60

        struct Burst {
            var first: Date
            var last: Date
            var count: Int
            var told: Seen.Told
        }

        private(set) var open: [String: Burst] = [:]

        mutating func add(_ changes: [String: Seen.Told], at: Date) {
            for (site, t) in changes {
                guard var b = open[site] else {
                    open[site] = Burst(first: at, last: at, count: 1, told: t)
                    continue
                }
                b.last = at
                b.count += 1
                b.told.replacedSafari += t.replacedSafari
                b.told.replaced += t.replaced
                b.told.removedSafari += t.removedSafari
                b.told.removed += t.removed
                b.told.new += t.new
                open[site] = b
            }
        }

        private static func due(_ b: Burst) -> Date {
            min(b.last.addingTimeInterval(quiet), b.first.addingTimeInterval(longest))
        }

        /// The lines of the sites whose time has come, which are then forgotten.
        mutating func due(now: Date) -> [String] {
            let sites = open.filter { Self.due($0.value) <= now }.keys.sorted()
            return sites.map { take($0) }
        }

        /// Every site's line now.
        mutating func write() -> [String] { open.keys.sorted().map { take($0) } }

        /// When the next line is due; nil: none waits.
        func next() -> Date? { open.values.map(Self.due).min() }

        private mutating func take(_ site: String) -> String {
            let b = open.removeValue(forKey: site)!
            return CookieWatch.line(site: site, b.told, count: b.count, first: b.first, last: b.last)
        }
    }

    /// A sign-in cookie: HttpOnly (only a server sets those; page scripts' analytics cookies
    /// can't be), or named for a token (some sites keep an ID token readable by their scripts).
    nonisolated static func isSignIn(name: String, httpOnly: Bool) -> Bool {
        httpOnly || name.range(of: "token", options: .caseInsensitive) != nil
    }

    /// The line for one copy of Safari's cookies into Claude's pages; nil when none was set.
    nonisolated static func copyLine(site: String, set: [HTTPCookie], fileAge: TimeInterval?) -> String? {
        guard !set.isEmpty else { return nil }
        let signIn = Set(set.filter { isSignIn(name: $0.name, httpOnly: $0.isHTTPOnly) }.map(\.name)).sorted()
        let shown =
            signIn.prefix(12).joined(separator: ", ") + (signIn.count > 12 ? ", and \(signIn.count - 12) more" : "")
        let age = fileAge.map { "written \(Self.age($0)) before" } ?? "age unknown"
        return "Your AI's page took \(set.count) of Safari's cookies for \(site) (Safari's cookie file \(age)); "
            + (signIn.isEmpty ? "no sign-in cookies" : "sign-in cookies: \(shown)")
    }

    nonisolated static func age(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s < 90 { return "\(Int(s)) s" }
        if s < 90 * 60 { return "\(Int(s / 60)) min" }
        if s < 48 * 3600 { return "\(Int(s / 3600)) h" }
        return "\(Int(s / 86400)) days"
    }

    private var seen = Seen()
    private var bursts = Bursts()
    /// Writes the next due line (`Bursts`); nil while none waits.
    private var writing: Task<Void, Never>?
    private let store: WKHTTPCookieStore
    private let record: @Sendable (String) -> Void
    /// When the changes not looked at yet began and last came; nil: none.
    private var unseen: (first: ContinuousClock.Instant, last: ContinuousClock.Instant)?
    /// Looks at the store until no change is left unseen: one at a time, so a look is never begun
    /// before the one before it is done with (FR-1356).
    private var looking: Task<Void, Never>?
    private var stopped = false

    /// A look waits until the store has been quiet this long (a page sets several cookies at
    /// once), but no longer than `longest` after the first change.
    static let quiet: Duration = .milliseconds(300)
    static let longest: Duration = .seconds(2)

    /// Reads the store: every cookie, since WebKit says only that something changed.
    private let read: @MainActor (WKHTTPCookieStore) async -> [HTTPCookie]?
    /// The domains Safari's cookies were copied for in the store.
    private let copiedDomains: @MainActor (WKHTTPCookieStore) -> Set<String>

    /// Whether the store is whole now: one still being filled is looked at for the log only, and
    /// `changed` isn't told.
    private let whole: @MainActor () -> Bool
    /// How often in a row a look the store doesn't answer is made (each waits 2 s).
    static let tries = 3

    /// Told what the store holds after a change, and the domains copied for (spec 013 FR-1353:
    /// Latchkey keeps its own sign-ins).
    private let changed: @MainActor ([HTTPCookie], Set<String>) async -> Void

    init(
        store: WKHTTPCookieStore, record: @escaping @Sendable (String) -> Void,
        read: @escaping @MainActor (WKHTTPCookieStore) async -> [HTTPCookie]? = LockedBrowser.holding,
        copiedDomains: @escaping @MainActor (WKHTTPCookieStore) -> Set<String> = LockedBrowser.copied(in:),
        whole: @escaping @MainActor () -> Bool = { true },
        changed: @escaping @MainActor ([HTTPCookie], Set<String>) async -> Void = { _, _ in }
    ) {
        self.store = store
        self.record = record
        self.read = read
        self.copiedDomains = copiedDomains
        self.whole = whole
        self.changed = changed
        super.init()
        store.add(self)  // held weakly by the store
    }

    /// Called once a copy of Safari's cookies is in the store (`LockedBrowser`).
    func copied(site: String, set: [HTTPCookie], fileAge: TimeInterval?) {
        if let line = Self.copyLine(site: site, set: set, fileAge: fileAge) { record(line) }
        seen.note(set, fromSafari: true)
    }

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor [weak self] in self?.look() }
    }

    /// Notes a change, and has it looked at once the store is quiet.
    private func look() {
        guard !stopped else { return }
        let now = ContinuousClock.now
        unseen = (unseen?.first ?? now, now)
        guard looking == nil else { return }
        looking = Task { @MainActor [weak self] in
            var unanswered = 0
            while let due = self?.due() {
                try? await Task.sleep(until: due, clock: .continuous)
                guard let self, !Task.isCancelled else { return }
                if let due = self.due(), due > .now { continue }
                unanswered = await self.lookNow() ? 0 : unanswered + 1
                // Not answered: the change is still unseen.
                if unanswered > 0, unanswered < Self.tries, !self.stopped { self.unseen = self.unseen ?? (due, due) }
            }
            self?.looking = nil
        }
    }

    private func due() -> ContinuousClock.Instant? {
        unseen.map { min($0.last + Self.quiet, $0.first + Self.longest) }
    }

    /// One look at the store, for every change so far; false when it didn't answer.
    @discardableResult
    func lookNow() async -> Bool {
        unseen = nil
        let wasWhole = whole()
        guard let (all, copied) = await Self.snapshot(of: store, read: read, copiedDomains: copiedDomains), !stopped
        else { return false }
        bursts.add(seen.told(now: all), at: Date())
        schedule()
        if wasWhole, whole() { await changed(all, copied) }
        return true
    }

    /// What the store holds, with the domains Safari's cookies were copied for, before or while it
    /// was read: a copy the answer still has may be forgotten by the time it comes (the pages
    /// closed, the Mac was unlocked), and would then pass for Latchkey's own sign-in (FR-1353).
    static func snapshot(
        of store: WKHTTPCookieStore,
        read: @MainActor (WKHTTPCookieStore) async -> [HTTPCookie]? = LockedBrowser.holding,
        copiedDomains: @MainActor (WKHTTPCookieStore) -> Set<String> = LockedBrowser.copied(in:)
    ) async -> (all: [HTTPCookie], copied: Set<String>)? {
        let before = copiedDomains(store)
        guard let all = await read(store) else { return nil }
        return (all, before.union(copiedDomains(store)))
    }

    /// Wakes when the next line is due. Every burst still open is due no later than one added
    /// after this sleep began (its quiet time ends sooner), so one wait at a time is enough.
    private func schedule() {
        guard writing == nil, let next = bursts.next() else { return }
        writing = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow)))
            guard let self, !Task.isCancelled else { return }
            writing = nil
            for line in bursts.due(now: Date()) { record(line) }
            schedule()
        }
    }

    /// Writes every line held back now: the log is about to be read (a report, latchkey_log).
    func write() {
        writing?.cancel()
        writing = nil
        for line in bursts.write() { record(line) }
    }

    /// A look now, as after a change WebKit announced (spec 005 FR-454).
    func check() { look() }

    /// A look still waiting for its answer is dropped: the store is going away.
    func stop() {
        stopped = true
        looking?.cancel()
        looking = nil
        write()
        store.remove(self)
    }
}
