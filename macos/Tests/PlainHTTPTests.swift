import Foundation
import Testing
import WebKit

@testable import Latchkey

/// Issue #34: Latchkey's own browser refused a site by name over plain HTTP ("The resource could
/// not be loaded because the App Transport Security policy requires the use of a secure
/// connection"), which Safari opens: a router's or printer's page, an intranet site. Web content
/// loads like a browser's; the app's own connections stay under App Transport Security
/// (FR-421b, ADR 0228). A server on this Mac under a `.localhost` name; no site on the network.
@MainActor @Suite struct PlainHTTPTests {
    nonisolated static let page = "<title>Printer</title><p>Toner 40%</p>"

    // Validates: FR-421b
    @Test func ownBrowserOpensASiteByNameOverPlainHTTP() async throws {
        let server = try await RoutedServer.start { _ in
            .init(headers: ["Content-Type: text/html; charset=utf-8"], body: Self.page)
        }
        defer { server.stop() }
        let b = LockedBrowser(cookies: { [] }, store: WKWebsiteDataStore.nonPersistent())
        defer { b.discard() }
        _ = try await b.open("http://printer.localhost:\(server.port)/")
        #expect(try await b.run("document.title") == "Printer")
        #expect(server.seen.contains { $0.host.hasPrefix("printer.localhost") }, "\(server.seen.map(\.host))")
    }

    /// Issue #54: a file Latchkey saves itself (one the page may not fetch: another site's)
    /// from a plain-HTTP name comes as Safari would get it, without the Owner's cookies (each
    /// copy of them is Secure), not refused by App Transport Security.
    // Validates: FR-421b
    @Test func latchkeySavesAFileFromAPlainHTTPName() async throws {
        let server = try await RoutedServer.start { r in
            r.path == "/missing"
                ? .init(status: "404 Not Found", body: "no")
                : .init(
                    headers: ["Content-Type: text/plain", "Content-Disposition: attachment; filename=\"toner.txt\""],
                    body: "Toner 40%")
        }
        defer { server.stop() }
        let cookie = HTTPCookie(properties: [
            .domain: "files.localhost", .path: "/", .name: "sid", .value: "secret", .secure: "TRUE",
        ])!
        let got = try await BrowserDownloads.fetchDirect(
            "http://files.localhost:\(server.port)/report", cookies: [cookie])
        defer { try? FileManager.default.removeItem(at: got.file) }
        #expect(try String(contentsOf: got.file, encoding: .utf8) == "Toner 40%")
        #expect(got.type?.hasPrefix("text/plain") == true, "\(String(describing: got.type))")
        #expect(got.disposition?.contains("toner.txt") == true)
        #expect(got.final == "http://files.localhost:\(server.port)/report")
        #expect(server.seen.allSatisfy { !$0.cookie }, "no cookie over plain HTTP")
        let missing = await #expect(throws: SafariBrowser.Failure.self) {
            _ = try await BrowserDownloads.fetchDirect("http://files.localhost:\(server.port)/missing", cookies: [])
        }
        #expect("\(String(describing: missing))".contains("answered 404"), "\(String(describing: missing))")
        // Over the limit by its length: refused before it arrives.
        await #expect(throws: SafariBrowser.Failure.self) {
            _ = try await PlainHTTPFetch.fetch(URL(string: "http://files.localhost:\(server.port)/report")!, limit: 3)
        }
    }

    /// A file that never finishes arriving is given up at the limit, with nothing left behind
    /// (Constitution II).
    // Validates: FR-421b
    @Test func aPlainHTTPFileThatNeverEndsIsGivenUpAtTheLimit() async throws {
        let server = try await HangingServerC.start(start: Data("Toner".utf8), promised: 1000)
        defer { server.stop() }
        let before = Self.staged()
        await #expect(throws: (any Error).self) {
            _ = try await PlainHTTPFetch.fetch(
                URL(string: "http://files.localhost:\(server.port)/report")!, limit: 1_000_000, within: .seconds(1))
        }
        // Another suite's download may have its own file there for a moment; one left behind stays.
        let deadline = ContinuousClock.now + .seconds(10)
        while !Self.staged().isSubset(of: before), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(Self.staged().isSubset(of: before), "no partial file is left")
    }

    nonisolated static func staged() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? []
        return Set(names.filter { $0.hasPrefix("latchkey-fetch-") })
    }

    /// The setting is for web content only: the app's own connections (the relay, updates) still
    /// refuse plain HTTP to a name.
    // Validates: FR-421b
    @Test func theAppsOwnConnectionsStillRefusePlainHTTP() async throws {
        let server = try await RoutedServer.start { _ in .init(body: "plain") }
        defer { server.stop() }
        let url = URL(string: "http://printer.localhost:\(server.port)/")!
        let error = await #expect(throws: URLError.self) { _ = try await URLSession.shared.data(from: url) }
        #expect(error?.code == .appTransportSecurityRequiresSecureConnection, "\(String(describing: error))")
        #expect(server.seen.isEmpty, "nothing was sent")
    }
}
