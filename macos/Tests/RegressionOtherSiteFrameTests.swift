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

    /// FR-498: a reference in another site's frame takes a click, a hover, typing, keys and the
    /// actions of FR-499b; saving from it says so and does nothing.
    // Validates: FR-498
    @Test func savingFromAnotherSitesFrameIsRefusedAndSaysWhatWorks() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.check.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.challenge(port: server.port), base: served(server))
        let check = try #require(await readUntilCheck(b))
        await #expect {
            _ = try await b.fetchFile(ref: check.ref, url: nil, maxBytes: 1000)
        } throws: { error in
            Self.said(error).contains("another site's frame") && Self.said(error).contains("click")
        }
        let hovered = try await b.hover(check.ref)
        #expect(hovered.page.title == "Just a moment...")
    }

    /// The button of another site's frame is held as one of the page's own is.
    // Validates: FR-478a
    @Test func aButtonInAnotherSitesFrameIsHeld() async throws {
        let check = """
            <body style="margin:0"><button id="h" style="width:280px;height:50px">Verify you are human</button>
            <script>
            var h = document.getElementById('h'), t;
            h.addEventListener('mousedown', function (e) { if (!e.isTrusted) return;
              // Held long enough, the button goes, as such a check's does.
              t = setTimeout(function () { h.remove(); top.postMessage('human', '*'); }, 1500);
            });
            h.addEventListener('mouseup', function () { clearTimeout(t); });
            </script></body>
            """
        let server = try await OneFileServer.start(type: "text/html", body: Data(check.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.challenge(port: server.port), base: served(server))
        let button = try #require(await readUntilCheck(b))
        #expect(try await b.click(button.ref).title != "Passed")
        #expect(try await b.click(button.ref, hold: .seconds(2)).title == "Passed")
    }

    /// A page, or a frame, that goes elsewhere by itself during a hold ends it: the document it
    /// went to gets no release at that place (commit review 2026-12-25).
    // Validates: FR-478a
    @Test(arguments: ["page", "same site's frame", "same site's frame, swapped", "other site's frame"])
    func aHoldEndsWithTheDocumentThatTookIt(place: String) async throws {
        let page = """
            <body style="margin:0"><button id="h" style="width:280px;height:50px">Verify you are human</button>
            <script>
            if (location.search) {
              document.body.textContent = 'Next';
              addEventListener('mouseup', function (e) { if (e.clientX >= 0) top.postMessage('human', '*'); }, true);
              addEventListener('message', function (e) { document.title = 'Passed'; });
            } else {
              document.getElementById('h').addEventListener('mousedown', function () {
                // An element of this name hides the document's own property from every world.
                setTimeout(function () {
                  document.body.insertAdjacentHTML('beforeend', '<form name="defaultView"></form>');
                }, 400);
                setTimeout(function () { location.href = '?next'; }, 800);
              });
            }
            </script></body>
            """
        let server = try await OneFileServer.start(type: "text/html", body: Data(page.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        let sameSite = """
            <body style="margin:0"><iframe src="/frame" style="border:0;width:300px;height:65px"></iframe>
            <script>addEventListener('message', function (e) { document.title = 'Passed'; });</script></body>
            """
        // The page takes the frame away and puts the next document's in its place.
        let swapped =
            sameSite + """
                <script>
                var f = document.querySelector('iframe');
                f.addEventListener('load', function () {
                  f.contentDocument.addEventListener('mousedown', function () {
                    setTimeout(function () { var n = f.cloneNode(); n.src = '/frame?next'; f.replaceWith(n); }, 500);
                  });
                });
                </script>
                """
        let html =
            ["page": page, "same site's frame": sameSite, "same site's frame, swapped": swapped][place]
            ?? Self.challenge(port: server.port)
        _ = try await b.open(html: html, base: served(server))
        let button = try #require(await readUntilCheck(b))
        let start = ContinuousClock.now
        let after = try await b.click(button.ref, hold: .seconds(8))
        #expect(after.title != "Passed", "the next document got the release")
        #expect(ContinuousClock.now - start < .seconds(8), "let go as it left")
    }

    /// Another site's frame drawn over the page's own button takes no hold, also where the page's
    /// scripts can't see it: in a closed shadow root, or an object (commit review 2026-12-25).
    // Validates: FR-478a
    @Test(arguments: ["iframe", "closed", "object"])
    func aHoldOnAButtonUnderAnotherSitesFrameIsLetGo(cover: String) async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data("<p>Over</p>".utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        let html = """
            <body style="margin:0"><button data-latchkey="e1" style="width:280px;height:50px">Hold</button>
            <div id="host"></div>
            <script>
            var cover = '\(cover)', f = document.createElement(cover === 'object' ? 'object' : 'iframe');
            f[cover === 'object' ? 'data' : 'src'] = 'http://localhost:\(server.port)/over';
            if (cover === 'object') f.type = 'text/html';
            f.style.cssText = 'position:absolute;left:0;top:0;width:300px;height:80px;border:0';
            var host = document.getElementById('host');
            (cover === 'closed' ? host.attachShadow({ mode: 'closed' }) : host).appendChild(f);
            </script>
            """
        _ = try await b.open(html: html, base: served(server))
        try await Task.sleep(for: .seconds(1))
        let start = ContinuousClock.now
        await #expect {
            _ = try await b.click("e1", hold: .seconds(10))
        } throws: { Self.said($0).contains("something else took the press") }
        #expect(ContinuousClock.now - start < .seconds(9), "let go at once")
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

    // MARK: typing and keys in another site's frame (issue #22)

    /// A form embedded from another site, as a payment form's fields are: a name field and a PIN
    /// field. Each trusted change is told to the page, which shows it in its title.
    static let form = """
        <title>Form</title>
        <body style="margin:0">
        <input id="name" aria-label="Name on card" style="display:block;width:200px">
        <input id="pin" type="password" aria-label="Card PIN" style="display:block;width:200px">
        <script>
        ['name', 'pin'].forEach(function (id) {
          var x = document.getElementById(id);
          x.addEventListener('input', function (ev) { if (ev.isTrusted) top.postMessage(id + '=' + (id === 'pin' ? x.value.length : x.value), '*'); });
          x.addEventListener('keydown', function (ev) {
            if (ev.isTrusted && ev.key === 'Enter') top.postMessage(id + ' enter', '*');
            // The frame's own script moves its focus on the key j.
            if (ev.isTrusted && ev.key === 'j') document.getElementById(id === 'name' ? 'pin' : 'name').focus();
          });
        });
        </script>
        </body>
        """

    /// The shop's page at 127.0.0.1 with the form in a frame of localhost. `stealFocus`: the page
    /// takes the focus back into its own field whenever the frame gets it; `stealOnInput`: as
    /// soon as the frame tells it a character came.
    static func shop(port: UInt16, stealFocus: Bool = false, stealOnInput: Bool = false) -> String {
        """
        <title>Checkout</title>
        <body style="margin:0">
        <input id="q" aria-label="Coupon">
        <iframe id="pay" src="http://localhost:\(port)/form" style="display:block;border:0;width:320px;height:80px"></iframe>
        <script>
        addEventListener('message', function (ev) { document.title = ev.data; \(stealOnInput ? "document.getElementById('q').focus();" : "") });
        \(stealFocus ? "addEventListener('blur', function () { setTimeout(function () { document.getElementById('q').focus(); }, 0); });" : "")
        </script>
        </body>
        """
    }

    /// The page read until the frame's field labelled `label` shows, at most 10 s.
    func readUntil(_ b: LockedBrowser, _ label: String) async throws -> PageScripts.Element? {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            let p = try await b.read(offset: 0)
            if let e = p.elements.first(where: { $0.label.hasPrefix(label) && $0.ref.hasPrefix("f") }) { return e }
            try await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }

    /// The page's title once it is `wanted`, else the last one seen, at most 5 s.
    func title(_ b: LockedBrowser, becomes wanted: String) async throws -> String {
        var seen = ""
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            seen = try await b.read(offset: 0).title
            if seen == wanted { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return seen
    }

    /// Issue #22: typing into a field of another site's frame types there with real keys, and a
    /// second typing replaces what it holds (Select All), as on the page.
    // Validates: FR-498
    @Test func typingIntoAFieldOfAnotherSitesFrameTypesThere() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.form.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.shop(port: server.port), base: served(server))
        let name = try #require(await readUntil(b, "Name on card"), "the frame's field isn't listed")
        _ = try await b.type(name.ref, text: "Ann Smith", submit: false)
        #expect(try await title(b, becomes: "name=Ann Smith") == "name=Ann Smith")
        _ = try await b.type(name.ref, text: "Bo", submit: true)
        #expect(try await title(b, becomes: "name enter") == "name enter", "Enter after the text")
        let again = try await b.read(offset: 0)
        #expect(again.elements.first { $0.ref == name.ref }?.value == "Bo", "\(again.elements)")
        #expect(again.elements.first { $0.label == "Coupon" }?.value == "", "nothing went into the page")
        #expect(
            b.record.secrets.contains("Ann Smith"), "what is typed into another site's frame is blanked in a report")
    }

    /// Issue #22: keys go to a control of another site's frame Claude names.
    // Validates: FR-498
    @Test func keysGoToAControlOfAnotherSitesFrameClaudeNames() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.form.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.shop(port: server.port), base: served(server))
        let pin = try #require(await readUntil(b, "Card PIN"))
        let r = try await b.press([try PageScripts.Key("4"), try PageScripts.Key("2")], ref: pin.ref)
        #expect(r.detail.contains("pressed 4, 2"), "\(r.detail)")
        #expect(try await title(b, becomes: "pin=2") == "pin=2")
        let p = try await b.read(offset: 0)
        #expect(p.elements.first { $0.ref == pin.ref }?.value == "(hidden)", "a PIN's value stays hidden")
    }

    /// Issue #22, security review: the page takes the focus back from the frame as the click
    /// puts it there: nothing is typed, into the frame or the page.
    // Validates: FR-498
    @Test func nothingIsTypedWhenThePageTakesTheFocusFromTheFrame() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.form.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.shop(port: server.port, stealFocus: true), base: served(server))
        let name = try #require(await readUntil(b, "Name on card"))
        await #expect {
            _ = try await b.type(name.ref, text: "Ann", submit: false)
        } throws: { error in
            Self.said(error).contains("Nothing was typed")
        }
        let p = try await b.read(offset: 0)
        #expect(p.elements.first { $0.label == "Coupon" }?.value == "", "nothing went into the page: \(p.elements)")
        #expect(p.title == "Checkout", "nothing went into the frame: \(p.title)")
    }

    /// Security review 2026-11-29: the page takes the focus as soon as the frame's field got a
    /// character: what follows never reaches the page (checked before every character).
    // Validates: FR-498
    @Test func thePageTakingTheFocusMidTypingGetsNoneOfTheText() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.form.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.shop(port: server.port, stealOnInput: true), base: served(server))
        let name = try #require(await readUntil(b, "Name on card"))
        await #expect {
            _ = try await b.type(name.ref, text: "4111111111111111", submit: false)
        } throws: { error in
            Self.said(error).contains("nothing more") || Self.said(error).contains("Nothing was typed")
        }
        let p = try await b.read(offset: 0)
        #expect(p.elements.first { $0.label == "Coupon" }?.value == "", "the page got typed text: \(p.elements)")
    }

    /// Security review 2026-11-29: the frame moves its focus to another of its fields on a key;
    /// the next key isn't pressed (asked before every key).
    // Validates: FR-498
    @Test func keysStopWhenTheFocusLeavesTheControlInTheFrame() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.form.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.shop(port: server.port), base: served(server))
        let name = try #require(await readUntil(b, "Name on card"))
        await #expect {
            _ = try await b.press([try PageScripts.Key("j"), try PageScripts.Key("k")], ref: name.ref)
        } throws: { error in
            Self.said(error).contains("the focus isn't on") && Self.said(error).contains("Pressed before: j")
        }
        // The j itself lands where the frame put the focus as it came (the browser's own
        // order); k is never pressed.
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await b.read(offset: 0).title == "pin=1", "only the j reached the frame")
    }
}
