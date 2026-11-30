import Foundation
import Testing

@testable import Latchkey

/// Issues #26 and #27: eBay's check page and Amazon's check box at sign-in stopped Latchkey's
/// browser, and Claude was told nothing about why. Such a step asks the person at the browser to
/// show they are human; Latchkey never does it for anyone, and now says so plainly (spec 005
/// FR-499, FR-499a; ADR 0214). Local fixture pages drawn like those checks, in real WebKit views;
/// no site on the network is reached.
@MainActor @Suite struct HumanCheckTests {
    func served(_ server: OneFileServer) -> URL { URL(string: "http://127.0.0.1:\(server.port)/")! }

    /// The page read until `done` holds for its answer (frames load after the page), at most 10 s.
    func answer(_ b: LockedBrowser, until done: (String) -> Bool) async throws -> String {
        let deadline = ContinuousClock.now + .seconds(10)
        var last = ""
        while ContinuousClock.now < deadline {
            last = PageScripts.answer(try await b.read(offset: 0))
            if done(last) { return last }
            try await Task.sleep(for: .milliseconds(200))
        }
        return last
    }

    /// A check's widget frame, as a CAPTCHA draws it: a checkbox; a click on it changes the title.
    static let widget = """
        <title>Widget</title>
        <body style="margin:0">
        <label style="display:block;padding:20px 12px"><input type="checkbox" id="cb"> I'm not a robot</label>
        <script>document.getElementById('cb').addEventListener('click', function () { top.postMessage('ticked', '*'); });</script>
        </body>
        """

    /// A sign-in page with the widget's frame at `path` of another site (localhost), in a closed
    /// shadow root when `closed` (as Cloudflare's), else in the page.
    static func signIn(port: UInt16, path: String, closed: Bool = false, size: String = "width:300px;height:78px")
        -> String
    {
        let place =
            closed
            ? "document.getElementById('host').attachShadow({ mode: 'closed' }).appendChild(f);"
            : "document.getElementById('host').appendChild(f);"
        return """
            <title>Sign in</title>
            <body style="margin:0">
            <h1>Sign in</h1>
            <input id="email" aria-label="Email">
            <div id="host"></div>
            <script>
            var f = document.createElement('iframe');
            f.src = 'http://localhost:\(port)\(path)';
            f.style.cssText = 'border:0;\(size)';
            \(place)
            addEventListener('message', function (ev) { document.title = 'Ticked'; });
            </script>
            </body>
            """
    }

    // Validates: FR-499, FR-499a
    @Test func aCloudflareCheckInAClosedShadowRootIsNamedAndItsCheckboxIsNotClicked() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.widget.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(
            html: Self.signIn(
                port: server.port, path: "/cdn-cgi/challenge-platform/h/b/turnstile/if/ov2", closed: true),
            base: served(server))
        let said = try await answer(b) { $0.contains("(in a frame of localhost)") }
        #expect(said.contains("this page asks the person to show they are human (Cloudflare's check)"), "\(said)")
        #expect(said.contains("in their own browser"), "\(said)")
        let page = try await b.read(offset: 0)
        let box = try #require(page.elements.first { $0.label.contains("not a robot") }, "\(page.elements)")
        await #expect {
            _ = try await b.click(box.ref)
        } throws: { error in
            guard case .failed(let m)? = error as? SafariBrowser.Failure else { return false }
            return m.contains("part of Cloudflare's check") && m.contains("nothing was done")
        }
        await #expect(throws: SafariBrowser.Failure.self) { _ = try await b.hover(box.ref) }
        #expect(try await b.read(offset: 0).title == "Sign in")
    }

    // Validates: FR-499
    @Test func aRecaptchaCheckboxIsNamedButItsInvisibleBadgeIsNot() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.widget.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(
            html: Self.signIn(port: server.port, path: "/recaptcha/api2/anchor?k=test&size=normal"),
            base: served(server))
        let said = try await answer(b) { $0.contains("Google's reCAPTCHA") }
        #expect(said.contains("asks the person to show they are human (Google's reCAPTCHA)"), "\(said)")

        // The invisible badge, as reCAPTCHA draws it on an ordinary sign-in page.
        let badge = try await OneFileServer.start(
            type: "text/html",
            body: Data("<title>Badge</title><body><a href=\"#\">protected by reCAPTCHA</a> Privacy - Terms</body>".utf8)
        )
        defer { badge.stop() }
        let quiet = LockedBrowser()
        defer { quiet.discard() }
        _ = try await quiet.open(
            html: Self.signIn(
                port: badge.port, path: "/recaptcha/api2/anchor?k=test&size=invisible",
                size: "width:256px;height:60px"),
            base: served(badge))
        let plain = try await answer(quiet) { $0.contains("(in a frame of localhost)") }
        #expect(plain.contains("(in a frame of localhost)"), "\(plain)")
        #expect(!plain.contains("show they are human"), "\(plain)")
    }

    /// eBay's check page (#26): a short page that only says it checks the browser.
    // Validates: FR-499
    @Test func aChallengePageIsNamed() async throws {
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(
            html: """
                <title>Pardon Our Interruption</title>
                <body><h1>Pardon Our Interruption...</h1>
                <p>As you were browsing something about your browser made us think you were a bot.</p>
                <p>Checking your browser before you access the site.</p></body>
                """,
            base: URL(string: "http://127.0.0.1:1/")!)
        let said = try await answer(b) { $0.contains("Latchkey:") }
        #expect(said.contains("asks the person to show they are human (a check that a person is at the browser)"))
    }

    /// Amazon's check (#27): a picture of characters to type, with its field.
    // Validates: FR-499
    @Test func aPictureCaptchaIsNamed() async throws {
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(
            html: """
                <title>Amazon.com</title>
                <body><form action="/errors/validateCaptcha">
                <img alt="captcha" src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" style="width:200px;height:70px">
                <input id="captchacharacters" name="field-keywords" aria-label="Type characters">
                <button>Continue</button></form></body>
                """,
            base: URL(string: "http://127.0.0.1:1/")!)
        let said = try await answer(b) { $0.contains("Latchkey:") }
        #expect(said.contains("asks the person to show they are human (a CAPTCHA)"), "\(said)")
    }

    /// A long page that only talks about such checks, and a plain sign-in page, aren't one.
    // Validates: FR-499
    @Test func aLongArticleAboutCaptchasAndAPlainSignInAreNotChecks() async throws {
        let article = String(
            repeating: "A CAPTCHA asks whether you are human; the box reads I'm not a robot. ", count: 80)
        #expect(
            HumanCheck.seen(title: "CAPTCHA", text: article, total: article.utf16.count, frames: [], marks: []) == nil)
        #expect(
            HumanCheck.seen(
                title: "Sign in", text: "Email\nPassword\nForgot your password?", total: 40,
                frames: ["https://www.youtube.com/embed/x", "https://js.stripe.com/v3/elements-inner-card.html"],
                marks: []) == nil)
        #expect(
            HumanCheck.seen(
                title: "Sign in", text: "", total: 0,
                frames: ["https://newassets.hcaptcha.com/captcha/v1/abc/static/hcaptcha.html#frame=checkbox"],
                marks: []) == "hCaptcha")
        #expect(HumanCheck.seen(title: "x", text: "", total: 0, frames: [], marks: ["press-and-hold"]) != nil)
    }

    /// Security review 2026-11-29: a page can't hide a widget by how it spells its address.
    // Validates: FR-499
    @Test func aWidgetsAddressIsMatchedHoweverItIsSpelled() {
        #expect(HumanCheck.widget(of: "https://www.google.com/recaptcha/api2/anchor?k=x&size=invisible") == nil)
        for a in [
            "https://www.google.com/recaptcha/api2/anchor?x=size=invisible&size=normal",
            "https://www.google.com/recaptcha/api2/anchor?bsize=invisible",
            "https://www.google.com/recaptcha/api2/%61nchor?k=x",
            "https://www.google.com//recaptcha/api2/anchor",
            "https://www.google.com/x/../recaptcha/api2/anchor",
            "https://newassets.hcaptcha.com./captcha/v1/static/hcaptcha.html?size=invisible",
        ] {
            #expect(HumanCheck.widget(of: a) != nil, "\(a)")
        }
        #expect(HumanCheck.widget(of: "https://evilhcaptcha.com/x") == nil)
        #expect(HumanCheck.widget(of: "https://www.google.com/recaptcha/api2/anchorage") == nil)
    }
}
