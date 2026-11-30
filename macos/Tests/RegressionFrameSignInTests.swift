import Foundation
import Testing

@testable import Latchkey

/// Issue #22 (spec 013 FR-1379, DL-316): logins_fill into a frame of the saved site that is
/// another origin (login.example.com in www.example.com), in Latchkey's own browser; never into
/// another site's frame. The rule (`PageScripts.fillHost(_:frames:)`) is tested on its own; the
/// typing itself on real WebKit views, a page at 127.0.0.1 and its sign-in frame at localhost,
/// with the rule's answer given by the test (a local server is http, and the rule types only on
/// https), so every check of the frame path runs as it does for a site.
@MainActor @Suite struct RegressionFrameSignInTests {
    static let login = SavedSignIn(title: "Ex", site: "example.com", user: "ann", password: "pw", otp: nil)

    // MARK: the rule

    // Validates: FR-1379
    @Test func aFrameOfTheSavedSiteFillsAndAnotherSitesNever() {
        let l = Self.login
        let own = PageScripts.fillHost(l, frames: [("https", "login.example.com")])
        #expect(own?.scheme == "https:" && own?.host == "login.example.com", "\(String(describing: own))")
        #expect(PageScripts.fillHost(l, frames: [("https", "example.com")])?.host == "example.com")
        #expect(PageScripts.fillHost(l, frames: [("http", "login.example.com")]) == nil, "https only")
        #expect(PageScripts.fillHost(l, frames: [("https", "login.example.net")]) == nil, "another site")
        #expect(PageScripts.fillHost(l, frames: [("https", "example.com.evil.test")]) == nil)
        #expect(
            PageScripts.fillHost(l, frames: [("https", "login.example.com"), ("https", "ads.other.test")]) == nil,
            "a frame of the site inside another site's frame")
        #expect(PageScripts.fillHost(l, frames: []) == nil)
        #expect(PageScripts.fillHost(l, frames: [("https", "")]) == nil)
        let shared = SavedSignIn(title: "H", site: "app.herokuapp.com", user: "ann", password: "pw", otp: nil)
        #expect(
            PageScripts.fillHost(shared, frames: [("https", "evil.herokuapp.com")]) == nil, "a shared host's other app")
    }

    // MARK: typing in the frame

    /// The sign-in frame: a user name and a password field. It tells the page each trusted
    /// character's count, and on "held" how many characters the password field holds.
    static let form = """
        <title>Sign in</title>
        <body style="margin:0">
        <input id="u" aria-label="Email" autocomplete="username" style="display:block;width:200px">
        <input id="p" type="password" aria-label="Password" autocomplete="current-password" style="display:block;width:200px">
        <script>
        var p = document.getElementById('p');
        p.addEventListener('input', function (ev) { if (ev.isTrusted) top.postMessage('pw=' + p.value.length, '*'); });
        addEventListener('message', function (ev) { if (ev.data === 'held') top.postMessage('held=' + p.value.length, '*'); });
        </script>
        </body>
        """

    static func page(port: UInt16, stealOnInput: Bool = false) -> String {
        """
        <title>Shop</title>
        <body style="margin:0">
        <input id="q" aria-label="Coupon">
        <iframe src="http://localhost:\(port)/signin" style="display:block;border:0;width:320px;height:80px"></iframe>
        <script>
        addEventListener('message', function (ev) { document.title = ev.data; \(stealOnInput ? "document.getElementById('q').focus();" : "") });
        window.held = function () { document.querySelector('iframe').contentWindow.postMessage('held', '*'); return 'ok'; };
        </script>
        </body>
        """
    }

    func served(_ server: OneFileServer) -> URL { URL(string: "http://127.0.0.1:\(server.port)/")! }

    func control(_ b: LockedBrowser, _ label: String) async throws -> PageScripts.Element? {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            let p = try await b.read(offset: 0)
            if let e = p.elements.first(where: { $0.label.hasPrefix(label) && $0.ref.hasPrefix("f") }) { return e }
            try await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }

    func title(_ b: LockedBrowser, startsWith wanted: String) async throws -> String {
        var seen = ""
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            seen = try await b.read(offset: 0).title
            if seen.hasPrefix(wanted) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return seen
    }

    /// The rule's answer for the local frame (the test's stand-in: http, as the server is): the
    /// frame at localhost in the page at 127.0.0.1, as the frame path hands it the chain.
    static let localFrame: ([(scheme: String, host: String)]) -> (scheme: String, host: String)? = { chain in
        chain.map(\.host) == ["localhost", "127.0.0.1"] && chain.allSatisfy { $0.scheme == "http" }
            ? ("http:", "localhost") : nil
    }

    /// The production rule with http allowed, for a site of localhost: every origin of the chain,
    /// the page's too, must be localhost's.
    static let onlyLocalhost: ([(scheme: String, host: String)]) -> (scheme: String, host: String)? = { chain in
        !chain.isEmpty && chain.allSatisfy { $0.host == "localhost" } ? ("http:", "localhost") : nil
    }

    // Validates: FR-1379
    @Test func aSavedPasswordIsTypedIntoTheFramesFieldAndEmptiedWithThePage() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.form.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.page(port: server.port), base: served(server))
        let pw = try #require(await control(b, "Password"), "the frame's password field isn't listed")
        let said = try await b.fillReal(
            ref: pw.ref, kind: "password", value: "pw-frame-22", host: "127.0.0.1", framesHost: Self.localFrame)
        #expect(said.contains("\"filled\""), "\(said)")
        #expect(try await title(b, startsWith: "pw=") == "pw=11", "typed key by key into the frame's field")
        _ = try await b.clearSignIn()
        _ = try await b.run("held()")
        #expect(try await title(b, startsWith: "held=") == "held=0", "emptied in the frame")
        let p = try await b.read(offset: 0)
        #expect(p.elements.first { $0.label == "Coupon" }?.value == "", "\(p.elements)")
    }

    /// A password never goes into a text field of the frame (FR-1372, there as on the page).
    // Validates: FR-1379
    @Test func aPasswordIsntTypedIntoTheFramesTextField() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.form.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.page(port: server.port), base: served(server))
        let email = try #require(await control(b, "Email"))
        let said = try await b.fillReal(
            ref: email.ref, kind: "password", value: "pw-frame-22", host: "127.0.0.1", framesHost: Self.localFrame)
        #expect(said.contains("notfield"), "\(said)")
        let p = try await b.read(offset: 0)
        #expect(p.elements.first { $0.ref == email.ref }?.value == "", "\(p.elements)")
    }

    /// DL-316: by the rule itself, the local frame is another site's (and http): nothing is typed.
    // Validates: FR-1379
    @Test func nothingIsTypedIntoAnotherSitesFrame() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.form.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.page(port: server.port), base: served(server))
        let pw = try #require(await control(b, "Password"))
        let site = SavedSignIn(title: "Shop", site: "127.0.0.1", user: "ann", password: "pw", otp: nil)
        let said = try await b.fillReal(
            ref: pw.ref, kind: "password", value: "pw-frame-22", host: "127.0.0.1",
            framesHost: { PageScripts.fillHost(site, frames: $0) })
        #expect(said.contains("othersite"), "\(said)")
        _ = try await b.run("held()")
        #expect(try await title(b, startsWith: "held=") == "held=0")
    }

    /// The page takes the focus as soon as the frame's field got a character: no more of the
    /// password goes, and none of it reaches the page.
    // Validates: FR-1379
    @Test func thePageTakingTheFocusMidFillGetsNoneOfThePassword() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.form.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.page(port: server.port, stealOnInput: true), base: served(server))
        let pw = try #require(await control(b, "Password"))
        let said = try await b.fillReal(
            ref: pw.ref, kind: "password", value: "pw-frame-22", host: "127.0.0.1", framesHost: Self.localFrame)
        #expect(said.contains("unheld"), "\(said)")
        let p = try await b.read(offset: 0)
        #expect(p.elements.first { $0.label == "Coupon" }?.value == "", "the page got the password: \(p.elements)")
        #expect(p.title == "pw=1", "one character went, then nothing more: \(p.title)")
        _ = try await b.clearSignIn()
        _ = try await b.run("held()")
        #expect(try await title(b, startsWith: "held=") == "held=0")
    }

    /// Security review 2026-11-29: the chain the rule sees ends with the page itself, so a frame
    /// of the site in a page of another site gets nothing (here the frame is localhost's, the
    /// page 127.0.0.1's).
    // Validates: FR-1379
    @Test func aFrameOfTheSiteInAPageOfAnotherSiteGetsNothing() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.form.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.page(port: server.port), base: served(server))
        let pw = try #require(await control(b, "Password"))
        let said = try await b.fillReal(
            ref: pw.ref, kind: "password", value: "pw-frame-22", host: "127.0.0.1", framesHost: Self.onlyLocalhost)
        #expect(said.contains("othersite"), "\(said)")
        _ = try await b.run("held()")
        #expect(try await title(b, startsWith: "held=") == "held=0")
    }

    /// The frame's own script checks the scheme Latchkey decided on: https asked of an http
    /// frame types nothing, whatever Swift's rule said.
    // Validates: FR-1379
    @Test func theFramesScriptRefusesAnotherScheme() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.form.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.page(port: server.port), base: served(server))
        let pw = try #require(await control(b, "Password"))
        let said = try await b.fillReal(
            ref: pw.ref, kind: "password", value: "pw-frame-22", host: "127.0.0.1",
            framesHost: { _ in ("https:", "localhost") })
        #expect(said.contains("wrongsite"), "\(said)")
        _ = try await b.run("held()")
        #expect(try await title(b, startsWith: "held=") == "held=0")
    }
}
