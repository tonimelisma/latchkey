import Foundation

/// The one owner of the kept sign-ins (FR-1353, FR-1356; ADR 0251): it decides which of the store's
/// cookies are Latchkey's own sign-ins, holds them, and writes their Keychain item. It runs on a
/// queue of its own: Keychain calls block, so they may hold up neither the main thread nor Swift's
/// shared threads (`.claude/rules/macos.md`).
///
/// What it holds in memory is always the newest; the Keychain item follows at most once per
/// `saveEvery`, the first change at once. A new store in this run is filled from memory, so only
/// Latchkey ending without `flush` (a crash) can lose changes, and then the newest `saveEvery`.
actor KeptSignIns {
    typealias Kept = OwnSessions.Kept
    typealias Contents = OwnSessions.Contents

    static let saveEvery: TimeInterval = 30
    /// A pass over the store's cookies this slow is worth a line in the log.
    static let slow: Duration = .milliseconds(100)
    /// Such a line is written at most this often.
    static let slowLineEvery: Duration = .seconds(600)

    private let queue = DispatchSerialQueue(label: "net.melisma.latchkey.kept-sign-ins", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let vault: any PairingVault
    private let saveEvery: TimeInterval
    private let record: @Sendable (String) -> Void
    private var held: Contents?
    /// `held` has changes the Keychain item doesn't.
    private var unsaved = false
    private var lastSave: DispatchTime?
    private var waiting = false
    private var saveFailed = false
    private var slowTold: ContinuousClock.Instant?

    init(vault: any PairingVault, saveEvery: TimeInterval, record: @escaping @Sendable (String) -> Void) {
        self.vault = vault
        self.saveEvery = saveEvery
        self.record = record
    }

    /// What is kept; nil when the item is there but can't be read now, which is never taken for
    /// "nothing kept" (`.claude/rules`): nothing is written over it then.
    private func contents() -> Contents? {
        if let held { return held }
        switch vault.lookup(OwnSessions.account) {
        case .absent: held = Contents()
        case .unreadable: return nil
        case .found(let data): held = try? JSONDecoder().decode(Contents.self, from: data)
        }
        return held
    }

    /// FR-1353: keeps the cookies of `all` (what the store holds) that reach an own site, in place
    /// of those kept before. `copied`: the domains a copy of Safari's cookies went to in the store:
    /// no cookie related to one is kept (the same domain, under it, or a wider one), whatever its
    /// name.
    func keep(_ all: [HTTPCookie], copied: Set<String>, sites: OwnSites, at: Date) {
        guard var c = contents() else { return }
        let start = ContinuousClock.now
        // A store's many cookies are of few domains: each domain is worked out once.
        let tainted = Set(c.cookies.map(\.domain) + all.map(\.domain)).filter { domain in
            Self.related(domain, to: copied)
        }
        let own = Set(all.map(\.domain)).filter { sites.reaches($0) && !tainted.contains($0) }
        let before = Dictionary(c.cookies.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        // Only Secure cookies: one a plain-HTTP answer set (FR-421b) could be an attacker's,
        // planted to be kept as the Owner's sign-in (security review 2026-11-30).
        var fresh = all.filter { $0.isSecure && own.contains($0.domain) }.compactMap {
            cookie -> Kept? in
            var k = Kept(cookie, kept: at)
            // An unchanged cookie keeps when it was first kept, for the 14 days of FR-1353.
            if let was = before[k.key], was.value == k.value { k.kept = was.kept }
            return k.expired(at: at) ? nil : k
        }
        // What was kept for a site this store took a copy for stays as it was kept: the store's
        // cookies there can't be told apart from the copy's.
        fresh += c.cookies.filter { tainted.contains($0.domain) && !$0.expired(at: at) }
        fresh.sort { $0.key < $1.key }
        let changed = fresh != c.cookies.sorted(by: { $0.key < $1.key })
        tell(ContinuousClock.now - start, cookies: all.count, sites: sites.sites.count)
        guard changed else { return }
        c.cookies = fresh
        held = c
        unsaved = true
        saveWhenDue()
    }

    /// Whether a cookie of `domain` is related to one of `copied`: the same domain, under it, or a
    /// wider one.
    static func related(_ domain: String, to copied: Set<String>) -> Bool {
        let d = OwnSessions.bare(domain)
        return copied.contains { $0 == d || $0.hasSuffix("." + d) || d.hasSuffix("." + $0) }
    }

    /// The kept sign-ins to set in a store: still reaching an own site, not expired. Nil when the
    /// item can't be read now.
    func kept(sites: OwnSites, at: Date) -> [HTTPCookie]? {
        contents()?.cookies.filter { $0.secure && !$0.expired(at: at) && sites.reaches($0.domain) }
            .compactMap(\.cookie)
    }

    /// Writes what the Keychain item doesn't have yet: Latchkey quits or the Mac goes to sleep.
    func flush() { save() }

    /// FR-1354: deletes the item, with what still waited to be written. It has happened when this
    /// returns, after every pass begun before it, so nothing removed is written back.
    nonisolated func removeAll() {
        queue.sync {
            assumeIsolated { me in
                me.vault.delete(OwnSessions.account)
                me.held = nil
                me.unsaved = false
            }
        }
    }

    private func saveWhenDue() {
        guard unsaved, !waiting else { return }
        guard let lastSave, lastSave + saveEvery > .now() else { return save() }
        waiting = true
        queue.asyncAfter(deadline: lastSave + saveEvery) { [weak self] in
            self?.assumeIsolated { me in
                me.waiting = false
                me.saveWhenDue()
            }
        }
    }

    private func save() {
        guard unsaved, let held, let data = try? JSONEncoder().encode(held) else { return }
        lastSave = .now()
        do {
            // Deleted and made anew, never updated in place: an item another program planted under
            // this name would keep its access list, and that program could read the sign-ins.
            try vault.write(data, OwnSessions.account)
            unsaved = false
            if saveFailed { record("Latchkey's own sign-ins are saved again") }
            saveFailed = false
        } catch {
            if !saveFailed { record("Latchkey's own sign-ins couldn't be saved; trying again: \(error)") }
            saveFailed = true
            saveWhenDue()
        }
    }

    private func tell(_ took: Duration, cookies: Int, sites: Int) {
        guard took > Self.slow, slowTold.map({ ContinuousClock.now - $0 > Self.slowLineEvery }) ?? true else { return }
        slowTold = .now
        let ms = Int(took / .milliseconds(1))
        record("Matching \(cookies) cookies with \(sites) saved sites took \(ms) ms")
    }
}
