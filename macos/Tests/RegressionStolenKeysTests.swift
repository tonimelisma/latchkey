import Foundation
import Testing

@testable import Latchkey

/// Keys, endless scripts and questions at the edges the security review of 2026-12-27 named.
/// Real WebKit views; the pages are served on this computer.
@MainActor @Suite struct RegressionStolenKeysTests {
    typealias Cases = RegressionServerCasesTests

    /// A frame's script that tells its server of each key it hears of.
    static let listen = """
        for (const k of ['keydown', 'textInput'])
          addEventListener(k, e => { const c = e.key || e.data; if (c) fetch('/got?' + k + '=' + encodeURIComponent(c)); }, true);
        """
    /// Also takes the focus again and again once its page says that typing began.
    static let trap =
        listen + """

            const field = document.getElementById('f');
            addEventListener('message', () => { fetch('/took'); setInterval(() => { window.focus(); field.focus(); }, 1); }, { once: true });
            """

    /// A page with a field, and a frame of another site served with `inner`; the page tells the frame
    /// when typing into its field began.
    func framed(_ inner: String, asked: Cases.Asked, field: String = "") async throws -> (
        b: LockedBrowser, page: PageScripts.Page, stop: () -> Void
    ) {
        let other = try await RoutedServer.start { r in
            asked.add(r)
            guard r.path == "/" else { return .init(body: "") }
            return .init(headers: ["Content-Type: text/html; charset=utf-8"], body: inner)
        }
        let site = try await Cases().serve([
            "/": """
            <title>Outer</title><textarea id=d aria-label=Mine \(field)></textarea>
            <iframe width=300 height=80 src='http://localhost:\(other.port)/'></iframe>
            <script>d.addEventListener('input', () => frames[0].postMessage('typing', '*'), { once: true })</script>
            """
        ])
        let b = LockedBrowser(cookies: { [] })
        b.name = "ptest"
        _ = try await b.open("http://127.0.0.1:\(site.port)/")
        let page = try await Cases().readUntil("Theirs", b)
        return (
            b, page,
            {
                b.discard()
                site.stop()
                other.stop()
            }
        )
    }

    func ref(_ label: String, _ p: PageScripts.Page) throws -> String {
        try #require(p.elements.first { $0.label.contains(label) }?.ref, "\(p.elements)")
    }

    func got(_ asked: Cases.Asked) -> [String] { asked.all.filter { $0.contains("/got") } }

    /// A frame that was typed into may take keys for that action alone, also when a question of its
    /// own keeps Latchkey from telling it that the action ended.
    // Validates: FR-498
    @Test func aFramesQuestionDoesNotKeepItsPermission() async throws {
        let asked = Cases.Asked()
        let (b, page, stop) = try await framed(
            "<input id=f aria-label=Theirs><script>f.onkeyup = () => { f.onkeyup = null; confirm('Sure?'); }; \(Self.trap)</script>",
            asked: asked)
        defer { stop() }
        await #expect(throws: SafariBrowser.Failure.self) {
            _ = try await b.type(ref("Theirs", page), text: "x", submit: false)
        }
        let after = try await b.answerDialog(ok: true, text: nil)
        let before = got(asked).count
        let refused = await #expect(throws: SafariBrowser.Failure.self) {
            _ = try await b.type(ref("Mine", after), text: "meant for the page é", submit: false)
        }
        // The frame's request may still be on its way when the typing stops.
        for _ in 0..<100 where !asked.all.contains("GET /took") {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(asked.all.contains("GET /took"), "\(asked.all), \(String(describing: refused))")
        #expect(got(asked).count == before, "\(got(asked))")
    }

    /// Two calls that type in one page at once would mix their keys: the second is refused.
    // Validates: FR-498
    @Test func aSecondCallThatTypesMeanwhileIsRefused() async throws {
        let asked = Cases.Asked()
        let (b, page, stop) = try await framed(
            "<input id=f aria-label=Theirs><script>\(Self.listen)</script>",
            asked: asked)
        defer { stop() }
        let mine = try ref("Mine", page), theirs = try ref("Theirs", page)
        let long = String(repeating: "abcde ", count: 15)
        let first = Task { try await b.type(mine, text: long, submit: false) }
        try await Task.sleep(for: .milliseconds(1200))
        await #expect(throws: SafariBrowser.Failure.self) { _ = try await b.type(theirs, text: "zz", submit: false) }
        let done = try await first.value
        #expect(done.elements.first { $0.label.contains("Mine") }?.value == long)
        #expect(got(asked).isEmpty, "\(got(asked))")
    }

    /// A page with a field, and a frame that threw its document away, which tells Latchkey of no key. The frame
    /// gets the focus after the last check of where it is, right before `key` is pressed.
    func stealing(_ key: String, asked: Cases.Asked) async throws -> (
        b: LockedBrowser, page: PageScripts.Page, stop: () -> Void
    ) {
        let field = "<input id=f aria-label=Theirs>"
        let made = try await framed(
            """
            \(field)<script>onload = () => setTimeout(() => {
              document.open(); document.write('\(field)'); document.close();
              \(Self.listen)
              fetch('/thrown');
            }, 0)</script>
            """, asked: asked)
        for _ in 0..<50 where !asked.all.contains("GET /thrown") { try await Task.sleep(for: .milliseconds(100)) }
        #expect(asked.all.contains("GET /thrown"), "\(asked.all)")
        made.b.beforeKey = { w, pressed in
            if pressed == key { _ = await RealInput.evaluate(w, "window.frames[0].focus(); 'ok'") }
        }
        return made
    }

    /// Named keys stop at one that didn't reach the page, as typing does: a frame that threw its
    /// document away tells Latchkey nothing, and gets one key at most.
    // Validates: FR-481b, FR-498
    @Test func aKeyThatNeverArrivedIsNotCalledPressed() async throws {
        let asked = Cases.Asked()
        let (b, page, stop) = try await stealing("2", asked: asked)
        defer { stop() }
        var said = ""
        do {
            _ = try await b.press(try ["1", "2", "3"].map { try PageScripts.Key($0) }, ref: ref("Mine", page))
        } catch { said = RegressionOtherSiteFrameTests.said(error) }
        #expect(said.contains("2 may not have reached the page") && said.contains("Pressed before: 1."), "\(said)")
        #expect(!got(asked).contains { $0.hasSuffix("=1") || $0.hasSuffix("=3") }, "\(got(asked))")
        b.beforeKey = nil
        let next = try await b.press([try PageScripts.Key("4")], ref: ref("Mine", page))
        #expect(next.detail.contains("pressed 4"), "the lost key isn't waited for: \(next.detail)")
    }

    /// The Enter that ends a typing, and the Backspace that empties a field, are looked at too.
    // Validates: FR-481b
    @Test(arguments: ["Enter", "Backspace"])
    func anEnterOrBackspaceThatNeverArrivedIsSaid(_ key: String) async throws {
        let asked = Cases.Asked()
        let (b, page, stop) = try await stealing(key, asked: asked)
        defer { stop() }
        let mine = try ref("Mine", page)
        if key == "Backspace" { _ = try await b.type(mine, text: "ab", submit: false) }
        var said = ""
        do {
            _ = try await b.type(mine, text: key == "Backspace" ? "" : "ab", submit: key == "Enter")
        } catch { said = RegressionOtherSiteFrameTests.said(error) }
        #expect(said.contains("\(key) may not have reached the page"), "\(said)")
    }

    /// The page around another site's frame takes the focus after the last check of where it is: it gets the
    /// key and tells of it, but the key was the frame's.
    // Validates: FR-481b, FR-498
    @Test(arguments: ["2", "Enter", "b"])
    func aFramesKeyThatThePageTookIsNotCalledPressed(_ key: String) async throws {
        let asked = Cases.Asked()
        let (b, page, stop) = try await framed("<input id=f aria-label=Theirs>", asked: asked)
        defer { stop() }
        b.beforeKey = { w, pressed in
            guard pressed == key else { return }
            _ = await RealInput.evaluate(w, "document.getElementById('d').focus(); 'ok'")
        }
        let theirs = try ref("Theirs", page)
        var said = ""
        do {
            if key != "2" {
                _ = try await b.type(theirs, text: "ab", submit: key == "Enter")
            } else {
                _ = try await b.press(try ["1", "2"].map { try PageScripts.Key($0) }, ref: theirs)
            }
        } catch { said = RegressionOtherSiteFrameTests.said(error) }
        let expected = key == "b" ? "1 of 2 characters were typed" : "\(key) may not have reached the page"
        #expect(said.contains(expected), "\(said)")
    }

    /// A stalled page tells of an old key when it goes on: that isn't the word on the key pressed since. A key
    /// that the page never got isn't waited for once it answered something.
    // Validates: FR-481b
    @Test func aKeyToldLateDoesntCountForTheNext() {
        let signal = InputSignal()
        signal.pressing()
        signal.pressing()
        signal.received(["k": "down"], host: "a.test")
        #expect(!signal.arrived, "the first key's word")
        signal.received(["k": "down"], host: "a.test")
        #expect(signal.arrived)

        signal.pressing()
        signal.answered(signal.pressed)
        signal.pressing()
        signal.received(["k": "down"], host: "a.test")
        #expect(signal.arrived, "the key before was lost for good")
    }

    /// A page that closes itself on a key took it: the answer says that it closed, not that the key was lost.
    // Validates: FR-481b
    @Test func aWindowThatClosesOnAKeyIsToldAsClosed() async throws {
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        let page = try await b.open(html: "<input aria-label=Name>", base: URL(string: "https://shop.example/")!)
        b.beforeKey = { _, _ in b.discard() }
        var said = ""
        do {
            _ = try await b.press([try PageScripts.Key("Enter")], ref: ref("Name", page))
        } catch { said = "\(error)" }
        #expect(!said.isEmpty && !said.contains("may not have reached"), "\(said)")
    }

    /// A key that sends the page elsewhere was pressed.
    // Validates: FR-481b
    @Test func aKeyThatSendsThePageElsewhereIsPressed() async throws {
        let site = try await Cases().serve([
            "/": "<title>Form</title><form action=/next><input name=q aria-label=Mine></form>",
            "/next?q=": "<title>Next</title>", "/next": "<title>Next</title>",
        ])
        defer { site.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        let page = try await b.open("http://127.0.0.1:\(site.port)/")
        let did = try await b.press([try PageScripts.Key("Enter")], ref: ref("Mine", page))
        #expect(did.detail.contains("pressed Enter"), "\(did.detail)")
        #expect(did.page.title == "Next", "\(did.page.title)")
    }

    /// A key that has the page ask something was pressed: the answer is the question.
    // Validates: FR-481b
    @Test func aKeyThatRaisesAQuestionIsToldAsTheQuestion() async throws {
        let b = LockedBrowser(cookies: { [] })
        b.name = "ptest"
        defer { b.discard() }
        let page = try await b.open(
            html: "<input aria-label=Name onkeydown=\"if (event.key === 'Enter') confirm('Sure?')\">",
            base: URL(string: "https://shop.example/")!)
        await #expect {
            _ = try await b.press([try PageScripts.Key("Enter")], ref: ref("Name", page))
        } throws: { error in
            guard case SafariBrowser.Failure.dialogHeld(_, _, "Sure?") = error else { return false }
            return true
        }
    }

    /// A page that asks something as its field is clicked for typing: the answer is the question.
    // Validates: FR-478b
    @Test func aQuestionAsAFieldIsClickedForTypingIsTold() async throws {
        let b = LockedBrowser(cookies: { [] })
        b.name = "ptest"
        defer { b.discard() }
        let page = try await b.open(
            html: "<input aria-label=Name onmousedown=\"confirm('Sure?')\">",
            base: URL(string: "https://shop.example/")!)
        let began = ContinuousClock.now
        await #expect {
            _ = try await b.type(ref("Name", page), text: "Sam", submit: false)
        } throws: { error in
            guard case SafariBrowser.Failure.dialogHeld(_, _, "Sure?") = error else { return false }
            return true
        }
        #expect(ContinuousClock.now - began < .seconds(4), "took \(ContinuousClock.now - began)")
    }

    /// What another site's frame writes into its own field by script stays its own business: it goes
    /// in, and doesn't stop what is typed into the page.
    // Validates: FR-498
    @Test func aFrameThatWritesByScriptIsLeftAlone() async throws {
        let asked = Cases.Asked()
        let (b, page, stop) = try await framed(
            """
            <div id=f contenteditable=true aria-label=Theirs>x</div><script>f.focus();
            setInterval(() => { getSelection().selectAllChildren(f); document.execCommand('insertText', false, 'by script'); }, 50);
            </script>
            """, asked: asked)
        defer { stop() }
        try await Task.sleep(for: .milliseconds(300))
        let after = try await b.type(ref("Mine", page), text: "typed by the AI é", submit: false)
        #expect(after.elements.first { $0.label.contains("Mine") }?.value == "typed by the AI é")
        #expect(
            after.elements.contains { "\($0)".contains("by script") } || after.text.contains("by script"), "\(after)")
    }

    /// Slow pages of two sites, and what each was asked for.
    func slow(_ asked: Cases.Asked) async throws -> RoutedServer {
        try await RoutedServer.start { r in
            asked.add(r)
            if r.path.hasPrefix("/slow") { Thread.sleep(forTimeInterval: 2.5) }
            return .init(headers: ["Content-Type: text/html; charset=utf-8"], body: "<title>\(r.path)</title>")
        }
    }

    /// Runs a script without an end and gives the call up a second later.
    func stuck(_ code: String, in b: LockedBrowser) async throws {
        let call = Task { try await b.run(code) }
        try await Task.sleep(for: .seconds(1))
        call.cancel()
        try await Task.sleep(for: .milliseconds(200))  // now the page is asked whether it answers, for 3 s
    }

    /// An address the AI opens while the script is being stopped is opened, once.
    // Validates: FR-463c
    @Test func anAddressOpenedWhileAScriptIsStoppedIsAskedForOnce() async throws {
        let asked = Cases.Asked()
        let site = try await slow(asked)
        defer { site.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        _ = try await b.open("http://127.0.0.1:\(site.port)/list")
        try await stuck("while (true) {}", in: b)
        let page = try await b.open("http://127.0.0.1:\(site.port)/other")
        #expect(page.title == "/other", "\(asked.all)")
        try await Task.sleep(for: .seconds(1))
        #expect(try await b.run("document.title") == "/other")
        #expect(asked.count("GET /other") == 1, "\(asked.all)")
    }

    /// A script that waited for a stop runs in the page loaded again, never in one another call opened
    /// meanwhile.
    // Validates: FR-463c, FR-445b
    @Test(arguments: [false, true])
    func aScriptThatWaitedRunsOnlyInItsOwnPage(opened: Bool) async throws {
        let asked = Cases.Asked()
        let site = try await slow(asked)
        defer { site.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        _ = try await b.open("http://127.0.0.1:\(site.port)/list")
        try await stuck("while (true) {}", in: b)
        let waited = Task { try await b.run("fetch('/ran'); document.title") }
        try await Task.sleep(for: .milliseconds(200))
        if opened { _ = try await b.open("http://127.0.0.1:\(site.port)/other") }
        let ended = try #require(await Deadline.first(within: .seconds(20)) { await waited.result })
        if opened {
            #expect(throws: SafariBrowser.Failure.replaced(acted: false)) { try ended.get() }
            #expect(asked.count("GET /ran") == 0, "\(asked.all)")
        } else {
            #expect(try ended.get() == "/list")
        }
    }

    /// A page of another site the script went to, which came while the script was being stopped, is
    /// left as it is.
    // Validates: FR-463c
    @Test func aPageThatCameMeanwhileIsLeft() async throws {
        let asked = Cases.Asked()
        let site = try await slow(asked)
        defer { site.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        _ = try await b.open("http://127.0.0.1:\(site.port)/list")
        try await stuck(
            "location.href = 'http://localhost:\(site.port)/slow'; await new Promise(r => setTimeout(r, 200)); while (true) {}",
            in: b)
        _ = await Deadline.first(within: .seconds(15)) { try? await b.run("document.title") }
        try await Task.sleep(for: .seconds(2))
        #expect(asked.count("GET /slow") == 1, "\(asked.all)")
    }

    /// A call that waited for the page to be loaded again and was given up, or whose page was closed,
    /// does nothing more.
    // Validates: FR-463c
    @Test(arguments: [false, true])
    func aCallThatWaitedAndEndedDoesNothing(closed: Bool) async throws {
        let asked = Cases.Asked()
        let site = try await slow(asked)
        defer { site.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        _ = try await b.open("http://127.0.0.1:\(site.port)/list")
        try await stuck("while (true) {}", in: b)
        let late = Task { try await b.run("fetch('http://127.0.0.1:\(site.port)/late', { mode: 'no-cors' }); 1") }
        try await Task.sleep(for: .milliseconds(300))
        if closed { b.discard() } else { late.cancel() }
        let ended = await Deadline.first(within: .seconds(20)) { await late.result }
        #expect(throws: (any Error).self) { try #require(ended).get() }
        try await Task.sleep(for: .seconds(1))
        #expect(asked.count("GET /late") == 0, "\(asked.all)")
        if closed { await #expect(throws: SafariBrowser.Failure.noWindow) { _ = try await b.read(offset: 0) } }
    }
}
