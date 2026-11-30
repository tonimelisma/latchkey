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
