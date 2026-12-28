import Foundation
import Testing
import WebKit

@testable import Latchkey

@Suite(.serialized) struct BrowserCookiePersistenceTests {
    func cookie(_ name: String, _ domain: String, secure: Bool = true, expires: Date? = nil) -> HTTPCookie {
        var p: [HTTPCookiePropertyKey: Any] = [.name: name, .value: "secret-" + name, .domain: domain, .path: "/"]
        if secure { p[.secure] = "TRUE" }
        if let expires { p[.expires] = expires }
        return HTTPCookie(properties: p)!
    }

    @Test func keepsOwnSecureCookiesEncryptedAndRestoresThem() async throws {
        let vault = MemoryVault()
        let file = URL.temporaryDirectory.appending(path: "browser-cookies-\(UUID().uuidString).enc")
        defer { try? FileManager.default.removeItem(at: file) }
        let keep = BrowserCookieVault(vault: vault, file: file)
        let own = cookie("session", "shop.example")
        await keep.keep(
            [own, cookie("bank", "bank.example"), cookie("plain", "plain.example", secure: false)],
            copied: ["bank.example"], at: Date())
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        let raw = try Data(contentsOf: file)
        #expect(String(data: raw, encoding: .utf8)?.contains("secret-session") != true, "the file is encrypted")
        #expect(vault.read("browser-cookie-key") != nil)
        let restored = await BrowserCookieVault(vault: vault, file: file).cookies()
        #expect(restored.map(\.name) == ["session"])
        #expect(restored.first?.value == "secret-session")
        #expect(restored.first?.domain == "shop.example")
    }

    @Test func aCopiedDomainIsNeverKept() async throws {
        let vault = MemoryVault()
        let file = URL.temporaryDirectory.appending(path: "browser-cookies-\(UUID().uuidString).enc")
        defer { try? FileManager.default.removeItem(at: file) }
        let keep = BrowserCookieVault(vault: vault, file: file)
        await keep.keep([cookie("session", "www.shop.example")], copied: ["example"], at: Date())
        let v = BrowserCookieVault(vault: vault, file: file)
        #expect(await v.cookies().isEmpty)
        await v.clear()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(vault.read("browser-cookie-key") == nil)
    }

    @Test func anExpiredOrInsecureCookieIsNotRestored() async throws {
        let vault = MemoryVault()
        let file = URL.temporaryDirectory.appending(path: "browser-cookies-\(UUID().uuidString).enc")
        defer { try? FileManager.default.removeItem(at: file) }
        let keep = BrowserCookieVault(vault: vault, file: file)
        await keep.keep(
            [
                cookie("old", "old.example", expires: Date(timeIntervalSinceNow: -60)),
                cookie("plain", "plain.example", secure: false),
            ],
            copied: [], at: Date())
        let v = BrowserCookieVault(vault: vault, file: file)
        #expect(await v.cookies().isEmpty)
    }

}
