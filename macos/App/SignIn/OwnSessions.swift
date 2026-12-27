import Foundation

/// Latchkey's own sign-ins (spec 013 FR-1350 to FR-1354): the sites Latchkey holds a
/// saved sign-in for take no copy of the Owner's Safari cookies, so a site renewing a copy never
/// signs Safari out; Latchkey signs in there itself, and keeps the cookies those sites set (its own
/// sign-ins) in a Keychain item of its own, across restarts. A site where Latchkey's own sign-in
/// couldn't finish falls back to Safari's sign-in until the next export.
@MainActor
final class OwnSessions {
    nonisolated static let account = "sign-in sessions"
    static let shared = OwnSessions(signIns: .shared, vault: KeychainVault())

    /// A cookie kept: what a browser needs to send it again, and when it was first kept.
    struct Kept: Codable, Equatable, Sendable {
        var name: String
        var value: String
        var domain: String
        var path: String
        var expires: Date?
        var secure: Bool
        var httpOnly: Bool
        var sameSite: String?
        var kept: Date

        var key: String { OwnSessions.key(domain, path, name) }

        init(_ c: HTTPCookie, kept: Date) {
            name = c.name
            value = c.value
            domain = c.domain
            path = c.path
            expires = c.expiresDate
            secure = c.isSecure
            httpOnly = c.isHTTPOnly
            sameSite = c.sameSitePolicy?.rawValue
            self.kept = kept
        }

        var cookie: HTTPCookie? {
            var p: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
            if let expires { p[.expires] = expires }
            if secure { p[.secure] = "TRUE" }
            if httpOnly { p[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            if let sameSite { p[.sameSitePolicy] = sameSite }
            return HTTPCookie(properties: p)
        }

        func expired(at: Date) -> Bool {
            if let expires { return expires <= at }
            return at.timeIntervalSince(kept) > OwnSessions.sessionLimit
        }
    }

    /// What is kept. An item written while sites could fall back to Safari's sign-in (`fellBack`,
    /// withdrawn FR-1352) still reads: the extra keys are left out (decided 2026-11-22: "Decide
    /// fresh each time").
    struct Contents: Codable, Equatable, Sendable {
        var cookies: [Kept] = []
    }

    /// A cookie with no expiry is kept this long at most (FR-1353).
    nonisolated static let sessionLimit: TimeInterval = 14 * 86400

    private let signIns: SignInStore
    /// What is kept, and its Keychain item, away from the main thread (FR-1356).
    private let keeper: KeptSignIns
    private let now: () -> Date
    /// Whether Sign-in is On (FR-1354: while Off, no site is an own one). The app sets it at
    /// start; until then (and in tests, which never reach the Owner's real sign-ins) it is Off.
    var on: () -> Bool = { false }
    /// The own sites, worked out once per export.
    private var sitesFor: (imported: Date, sites: OwnSites)?

    init(
        signIns: SignInStore, vault: any PairingVault, now: @escaping () -> Date = Date.init,
        saveEvery: TimeInterval = KeptSignIns.saveEvery,
        record: @escaping @Sendable (String) -> Void = { EventLog.shared.record(.browser, $0) }
    ) {
        self.signIns = signIns
        self.keeper = KeptSignIns(vault: vault, saveEvery: saveEvery, record: record)
        self.now = now
    }

    /// The same cookie whatever form its domain takes.
    nonisolated static func key(_ domain: String, _ path: String, _ name: String) -> String {
        "\(bare(domain))\t\(path)\t\(name)"
    }

    nonisolated static func key(of c: HTTPCookie) -> String { key(c.domain, c.path, c.name) }

    nonisolated static func bare(_ domain: String) -> String {
        var d = domain.lowercased()
        if d.hasPrefix(".") { d.removeFirst() }
        if d.hasSuffix(".") { d.removeLast() }
        return d
    }

    /// The sites Latchkey signs in to itself: those it holds a sign-in for; none while Sign-in is
    /// Off.
    private func own() -> OwnSites {
        guard on(), case .some(let held) = signIns.load() else { return .none }
        if let s = sitesFor, s.imported == held.imported { return s.sites }
        let sites = OwnSites(Set(held.logins.map(\.site)).sorted())
        sitesFor = (held.imported, sites)
        return sites
    }

    /// FR-1350, FR-1351: whether `host` is a site Latchkey signs in to itself.
    func isOwn(_ host: String) -> Bool {
        let h = Self.bare(host)
        guard !h.isEmpty else { return false }
        return own().sites.contains { SiteMatch.fills(site: $0, on: "https://\(h)/") }
    }

    /// The own site `host` belongs to, if any (for what Claude is told, FR-1355).
    func ownSite(_ host: String) -> String? {
        let h = Self.bare(host)
        guard !h.isEmpty else { return nil }
        return own().sites.first { SiteMatch.fills(site: $0, on: "https://\(h)/") }
    }

    /// FR-1350: whether a cookie of `domain` reaches an own site (`OwnSites.reaches`).
    func reaches(_ domain: String) -> Bool { own().reaches(domain) }

    /// FR-1353: keeps the cookies of `all` (what the store holds now) that reach an own site
    /// (`KeptSignIns.keep`). `copied`: the domains a copy of Safari's cookies went to in the store.
    func keep(_ all: [HTTPCookie], copied: Set<String> = []) async {
        // Read here, not on the queue: Remove All empties the sites before it deletes the item, so
        // a pass that comes after it finds none.
        let sites = own()
        guard !sites.isEmpty else { return }
        await keeper.keep(all, copied: copied, sites: sites, at: now())
    }

    /// The kept sign-ins to set in a store: still reaching an own site, not expired. Nil while
    /// there is no telling: Sign-in is Off, no site is an own one, or the item can't be read.
    func toFill() async -> [HTTPCookie]? {
        let sites = own()
        guard !sites.isEmpty else { return nil }
        return await keeper.kept(sites: sites, at: now())
    }

    func kept() async -> [HTTPCookie] { await toFill() ?? [] }

    /// Writes what waits to be written (FR-1356): Latchkey quits or the Mac goes to sleep.
    func flush() async { await keeper.flush() }

    /// FR-1354: Remove All and uninstalling.
    func removeAll() {
        keeper.removeAll()
        sitesFor = nil
    }
}
