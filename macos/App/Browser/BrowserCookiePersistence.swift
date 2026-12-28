import CryptoKit
import Foundation
import WebKit

/// Cookies the offscreen browser set itself, kept across app launches for session continuity.
/// Only Secure cookies are kept, never a cookie for a domain Safari's cookies were copied into,
/// and the file is encrypted with a random key in Latchkey's Keychain. It is a cookie archive,
/// not a WebKit profile: localStorage, IndexedDB and service workers are not kept.
actor BrowserCookieVault {
    static let account = "browser-cookie-key"
    static let sessionLimit: TimeInterval = 14 * 86400
    static let shared = BrowserCookieVault(
        vault: KeychainVault(),
        file: URL.applicationSupportDirectory.appending(path: "Latchkey/browser-cookies.enc"),
        enabled: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil)

    private let queue = DispatchSerialQueue(label: "net.melisma.latchkey.browser-cookies", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let vault: any PairingVault
    private let file: URL
    private let enabled: Bool
    private let now: () -> Date

    init(vault: any PairingVault, file: URL, enabled: Bool = true, now: @escaping () -> Date = Date.init) {
        self.vault = vault
        self.file = file
        self.enabled = enabled
        self.now = now
    }

    /// The cookies still valid now, or nil when the archive exists but cannot be read. A missing
    /// archive is an empty set; an unreadable one is never overwritten.
    private func stored() -> [OwnSessions.Kept]? {
        if !FileManager.default.fileExists(atPath: file.path) { return [] }
        guard case .found(let keyData) = vault.lookup(Self.account),
            let data = try? Data(contentsOf: file),
            let box = try? AES.GCM.SealedBox(combined: data),
            let clear = try? AES.GCM.open(box, using: SymmetricKey(data: keyData)),
            let kept = try? JSONDecoder().decode([OwnSessions.Kept].self, from: clear)
        else { return nil }
        let at = now()
        return kept.filter { !expired($0, at: at) }
    }

    private func expired(_ k: OwnSessions.Kept, at: Date) -> Bool {
        if let expires = k.expires { return expires <= at }
        return at.timeIntervalSince(k.kept) > Self.sessionLimit
    }

    /// What can be given back to a new store.
    func cookies() -> [HTTPCookie] {
        guard enabled, let kept = stored() else { return [] }
        return kept.compactMap(\.cookie)
    }

    /// Replaces the archive with the store's own fully described cookies, never ones related to
    /// a domain Safari's cookies were copied into. Secure cookies only, as ADR 0153 requires for
    /// kept sign-ins: an insecure cookie could be planted over plain HTTP.
    func keep(_ all: [HTTPCookie], copied: Set<String>, at: Date) {
        guard enabled, var previous = stored() else { return }
        let old = Dictionary(previous.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let before = previous
        previous = all.filter { $0.isSecure && !KeptSignIns.related($0.domain, to: copied) }.compactMap { cookie in
            var k = OwnSessions.Kept(cookie, kept: at)
            if let was = old[k.key], was.value == k.value { k.kept = was.kept }
            return expired(k, at: at) ? nil : k
        }.sorted { $0.key < $1.key }
        guard previous != before else { return }
        guard let clear = try? JSONEncoder().encode(previous), let keyData = key(create: true),
            let sealed = try? AES.GCM.seal(clear, using: SymmetricKey(data: keyData)).combined
        else { return }
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try sealed.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            EventLog.shared.record(.browser, "Own-browser cookies could not be kept", error: true)
        }
    }

    func clear() {
        guard enabled else { return }
        try? FileManager.default.removeItem(at: file)
        vault.delete(Self.account)
    }

    private func key(create: Bool) -> Data? {
        switch vault.lookup(Self.account) {
        case .found(let data): return data
        case .unreadable: return nil
        case .absent:
            guard create else { return nil }
            let key = SymmetricKey(size: .bits256)
            let data = key.withUnsafeBytes { Data($0) }
            do {
                try vault.write(data, Self.account)
                return data
            } catch {
                return nil
            }
        }
    }
}
