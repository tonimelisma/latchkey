import Foundation

/// The sites Latchkey signs in to itself, prepared once per import so that asking whether a
/// cookie's domain reaches one is a few set lookups, however many sites there are (FR-1356). A
/// value: the main thread's questions and the cookie passes in the background use the same one.
struct OwnSites: Sendable {
    let sites: [String]
    private let exact: Set<String>
    /// Each site and every wider domain of it ("accounts.g.test": itself, "g.test", "test").
    private let atOrAbove: Set<String>
    private let registered: Set<String>

    static let none = OwnSites([])

    init(_ sites: [String]) {
        self.sites = sites
        exact = Set(sites)
        atOrAbove = Set(sites.flatMap { [$0] + Self.wider($0) })
        registered = Set(sites.compactMap(SiteMatch.registered))
    }

    var isEmpty: Bool { sites.isEmpty }

    /// FR-1350: whether a cookie of `domain` reaches an own site: the domain is one, is under one,
    /// or is a wider domain of one (".google.com" reaches accounts.google.com), or both belong to
    /// one registered site.
    func reaches(_ domain: String) -> Bool {
        let d = OwnSessions.bare(domain)
        guard !d.isEmpty, !isEmpty else { return false }
        if atOrAbove.contains(d) || Self.wider(d).contains(where: exact.contains) { return true }
        return SiteMatch.registered(d).map(registered.contains) ?? false
    }

    /// Every domain above `name`: what follows each of its dots.
    private static func wider(_ name: String) -> [String] {
        name.indices.filter { name[$0] == "." }.map { String(name[name.index(after: $0)...]) }
    }
}
