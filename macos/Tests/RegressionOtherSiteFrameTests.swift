import Foundation
import Testing

@testable import Latchkey

/// regressions-browser.browser_cloudflare_check_in_own_browser (problem reports 2026-11-29, 0.8.266):
/// a site behind Cloudflare's managed challenge stayed on "Performing security verification" in
/// Latchkey's own browser, while Safari, signed in, passed. Measured (docs/research/
/// 2026-11-29-cloudflare-challenge.md): the challenge asks a fresh visitor to tick "Verify you are
/// human", in a frame of challenges.cloudflare.com that sits in a closed shadow root, with the
/// checkbox in a closed shadow root of its own; Latchkey listed neither the frame nor anything in
/// it, so Claude had nothing to click. A real click of Latchkey's own mouse on the checkbox
/// passed the challenge in under a second. Here the page is at 127.0.0.1 and its check in a frame
/// of localhost (another site to the browser), drawn the same way, and only a trusted click counts.
/// Spec 005 FR-496 to FR-498. Real WebKit views; no site on the network is reached.
@MainActor @Suite struct RegressionOtherSiteFrameTests {
    /// The check, as Cloudflare's frame draws it: a checkbox in a closed shadow root; a click a
    /// script made doesn't count.
    static let check = """
        <title>Check</title>
        <body style="margin:0">
        <div id="w"></div>
        <script>
        var root = document.getElementById('w').attachShadow({ mode: 'closed' });
        root.innerHTML = '<label style="display:block;padding:20px 12px"><input type="checkbox" id="cb"> Verify you are human</label>';
        root.getElementById('cb').addEventListener('click', function (ev) {
          top.postMessage(ev.isTrusted ? 'human' : 'script', '*');
        });
        </script>
        </body>
        """

    /// The check at the frame's very edge: the pointer, coming from a little to the left, passes
    /// over the page before it reaches the frame.
    static let edgeCheck = check.replacingOccurrences(of: "padding:20px 12px", with: "padding:20px 0")

    /// The challenge page: its frame in a closed shadow root, as Cloudflare's page has it.
    /// `cover`: something of the page drawn over the frame; `seeThrough`: the frame made
    /// see-through; `coverOnPointer`: the page puts a cover over the frame as soon as it sees the
    /// pointer.
    static func challenge(
        port: UInt16, cover: Bool = false, hiddenFrame: Bool = false, seeThrough: Bool = false,
        coverOnPointer: Bool = false
    ) -> String {
        let size =
            (hiddenFrame ? "width:1px;height:1px" : "width:300px;height:65px") + (seeThrough ? ";opacity:0" : "")
        let trap =
            coverOnPointer
            ? """
            var passed = false;
            document.addEventListener('mousemove', function () { passed = true; }, true);
            document.addEventListener('mouseout', function () {
              if (!passed || document.getElementById('late')) return;
              setTimeout(function () {
                var d = document.createElement('div'); d.id = 'late'; d.textContent = 'Late cover';
                d.style.cssText = 'position:absolute;left:0;top:0;width:900px;height:400px;z-index:9;background:rgba(0,0,0,0.01)';
                d.addEventListener('mousedown', function () { document.title = 'Cover took it'; });
                document.body.appendChild(d);
              }, 0);
            }, true);
            """
            : ""
        let over =
            cover
            ? #"<div id="over" style="position:absolute;left:0;top:0;width:900px;height:400px;z-index:9;background:rgba(0,0,0,0.01)">Cover</div>"#
            : ""
        return """
            <title>Just a moment...</title>
            <body style="margin:0">
            <h1>Performing security verification</h1>
            <div id="host" style="width:600px;height:80px;margin-left:100px"></div>
            <input id="q" aria-label="Search box">
            \(over)
            <script>
            var r = document.getElementById('host').attachShadow({ mode: 'closed' });
            var f = document.createElement('iframe');
            f.src = 'http://localhost:\(port)/challenge';
            f.style.cssText = 'border:0;\(size)';
            r.appendChild(f);
            // The page's own script moves the focus into the frame: on the key x, or (once asked)
            // as soon as its field gets the focus.
            var q = document.getElementById('q');
            q.addEventListener('keydown', function (ev) { if (ev.key === 'x') f.focus(); });
            q.addEventListener('focus', function () { if (window.stealOnFocus) setTimeout(function () { f.focus(); }, 0); });
            window.reloadCheck = function () { f.src = 'http://localhost:\(port)/challenge?again'; return 'ok'; };
            addEventListener('message', function (ev) { document.title = ev.data === 'human' ? 'Passed' : 'Refused ' + ev.data; });
            \(trap)
            </script>
            </body>
            """
    }

    static func said(_ error: any Error) -> String {
        if case .failed(let m)? = error as? SafariBrowser.Failure { return m }
        return "\(error)"
    }

    func served(_ server: OneFileServer) -> URL { URL(string: "http://127.0.0.1:\(server.port)/")! }

    /// The page read until the frame's check shows in it (the frame loads after the page), at
    /// most 10 s.
    func readUntilCheck(_ b: LockedBrowser) async throws -> PageScripts.Element? {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            let p = try await b.read(offset: 0)
            if let e = p.elements.first(where: { $0.label.contains("Verify you are human") }) { return e }
            try await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }

    // Validates: FR-496, FR-497
    @Test func theCheckInAnotherSitesFrameIsListedAndAClickOfTheMousePassesIt() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.check.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.challenge(port: server.port), base: served(server))
        let check = try #require(await readUntilCheck(b), "the check in localhost's frame isn't listed")
        #expect(check.ref.hasPrefix("f"), "\(check)")
        #expect(check.kind == "field:checkbox", "\(check)")
        #expect(check.label.contains("in a frame of localhost"), "\(check)")
        let after = try await b.click(check.ref)
        #expect(after.title == "Passed", "\(after.title)")
    }

    /// FR-498: a reference in another site's frame takes a click and a hover; typing there says so
    /// and types nothing.
    // Validates: FR-498
    @Test func typingIntoAnotherSitesFrameIsRefusedAndSaysWhatWorks() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.check.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.challenge(port: server.port), base: served(server))
        let check = try #require(await readUntilCheck(b))
        await #expect {
            _ = try await b.type(check.ref, text: "x", submit: false)
        } throws: { error in
            Self.said(error).contains("another site's frame") && Self.said(error).contains("click")
        }
        let hovered = try await b.hover(check.ref)
        #expect(hovered.page.title == "Just a moment...")
    }

    /// FR-497: something of the page drawn over the frame at the check takes no click meant for
    /// the check: nothing is clicked, and the answer says what is there.
    // Validates: FR-497
    @Test func aClickIsNotMadeWhenThePageDrawsOverTheFrame() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.check.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.challenge(port: server.port, cover: true), base: served(server))
        let check = try #require(await readUntilCheck(b))
        await #expect {
            _ = try await b.click(check.ref)
        } throws: { error in
            Self.said(error).contains("draws something over")
        }
        let page = try await b.read(offset: 0)
        #expect(page.title == "Just a moment...", "\(page.title)")
    }

    /// FR-496: a reference names the element it was given to: once the frame shows a new page,
    /// the old reference reaches nothing in it.
    // Validates: FR-496
    @Test func aReferenceFromTheFramesEarlierPageReachesNothing() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.check.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.challenge(port: server.port), base: served(server))
        let old = try #require(await readUntilCheck(b))
        _ = try await b.run("reloadCheck()")
        try await Task.sleep(for: .milliseconds(500))
        let new = try #require(await readUntilCheck(b))
        #expect(new.ref != old.ref, "\(old.ref) \(new.ref)")
        await #expect(throws: SafariBrowser.Failure.self) { _ = try await b.click(old.ref) }
        let page = try await b.read(offset: 0)
        #expect(page.title == "Just a moment...", "\(page.title)")
    }

    /// A frame too small to show anything (an ad script's 1×1 frame) adds nothing to the list.
    // Validates: FR-496
    @Test func aFrameThatShowsNothingAddsNothing() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.check.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.challenge(port: server.port, hiddenFrame: true), base: served(server))
        try await Task.sleep(for: .seconds(1))
        let p = try await b.read(offset: 0)
        #expect(!p.elements.contains { $0.ref.hasPrefix("f") }, "\(p.elements)")
    }

    /// Security review 2026-11-29: after a click in another site's frame the focus is in it; keys
    /// then aren't pressed there (FR-498).
    // Validates: FR-498
    @Test func keysAfterAClickInAnotherSitesFrameAreNotPressedThere() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.check.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.challenge(port: server.port), base: served(server))
        let check = try #require(await readUntilCheck(b))
        _ = try await b.click(check.ref)
        await #expect {
            _ = try await b.press([try PageScripts.Key("a")], ref: nil)
        } throws: { error in
            Self.said(error).contains("the focus is in another site's frame")
        }
    }

    /// Security review 2026-11-29: a frame the page makes see-through isn't clicked, though it
    /// is what the page has at that point (FR-497).
    // Validates: FR-497
    @Test func aFrameThePageMakesSeeThroughIsNotClicked() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.check.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.challenge(port: server.port, seeThrough: true), base: served(server))
        let check = try #require(await readUntilCheck(b))
        await #expect {
            _ = try await b.click(check.ref)
        } throws: { error in
            Self.said(error).contains("doesn't show")
        }
        #expect(try await b.read(offset: 0).title == "Just a moment...")
    }

    /// Security review 2026-11-29: the page puts a cover over the frame as the pointer leaves the
    /// page for the frame (it passes over the page first): the click meant for the frame isn't made, or, if the
    /// cover came only as the button went down, the answer says the press went elsewhere. The
    /// check is never passed by a press the page redirected, and nothing is taken for it.
    // Validates: FR-497
    @Test func aCoverPutUpAsThePointerComesTakesNoClickMeantForTheFrame() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.edgeCheck.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.challenge(port: server.port, coverOnPointer: true), base: served(server))
        let check = try #require(await readUntilCheck(b))
        await #expect(throws: SafariBrowser.Failure.self) { _ = try await b.click(check.ref) }
        let title = try await b.read(offset: 0).title
        #expect(title != "Passed", "\(title)")
        #expect(title != "Cover took it", "the press was made though the cover was found first: \(title)")
    }

    /// Commit review 2026-11-29: the page's own script moves the focus into another site's frame
    /// on a key; the next key isn't pressed there (FR-498).
    // Validates: FR-498
    @Test func aKeyIsNotPressedOnceThePageMovesTheFocusIntoAnotherSitesFrame() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.check.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        let page = try await b.open(html: Self.challenge(port: server.port), base: served(server))
        let field = try #require(page.elements.first { $0.label == "Search box" }, "\(page.elements)")
        _ = try #require(await readUntilCheck(b))
        await #expect {
            _ = try await b.press([try PageScripts.Key("x"), try PageScripts.Key("y")], ref: field.ref)
        } throws: { error in
            Self.said(error).contains("the focus is in another site's frame")
                && Self.said(error).contains("Pressed before: x")
        }
    }

    /// Commit review 2026-11-29: the page moves the focus into another site's frame as its field
    /// gets it; typing doesn't start (FR-498).
    // Validates: FR-498
    @Test func typingDoesntStartWhenThePageMovesTheFocusIntoAnotherSitesFrame() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.check.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        let page = try await b.open(html: Self.challenge(port: server.port), base: served(server))
        let field = try #require(page.elements.first { $0.label == "Search box" }, "\(page.elements)")
        _ = try #require(await readUntilCheck(b))
        _ = try await b.run("window.stealOnFocus = true; 'ok'")
        await #expect {
            _ = try await b.type(field.ref, text: "hello", submit: false)
        } throws: { error in
            Self.said(error).contains("Nothing was typed")
        }
    }
}
