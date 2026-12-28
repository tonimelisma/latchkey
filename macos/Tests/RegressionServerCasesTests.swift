import Foundation
import Testing

@testable import Latchkey

/// Cases the Linux browser's tests had and Latchkey's own browser on the Mac had none for (2026-12-28).
/// Real WebKit views; the pages are served on this computer.
@MainActor @Suite(.serialized) struct RegressionServerCasesTests {
    /// Serves `pages` by path; 127.0.0.1 and localhost are two sites to the browser.
    func serve(_ pages: [String: String]) async throws -> RoutedServer {
        try await RoutedServer.start { request in
            guard let page = pages[request.path] else { return .init(status: "404 Not Found") }
            return .init(headers: ["Content-Type: text/html; charset=utf-8"], body: page)
        }
    }

    /// The page read until something labelled `label` is listed (a frame loads after its page), at
    /// most 10 s.
    func readUntil(_ label: String, _ b: LockedBrowser) async throws -> PageScripts.Page {
        let deadline = ContinuousClock.now + .seconds(10)
        var p = try await b.read(offset: 0)
        while !p.elements.contains(where: { $0.label.contains(label) }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
            p = try await b.read(offset: 0)
        }
        return p
    }

    enum Place: String, CaseIterable { case page, ownFrame, otherFrame, ownFrameInAClosedPart }

    /// A page draws a press-and-hold button and a field where its scripts can't look.
    // Validates: FR-466a, FR-478a
    @Test(arguments: Place.allCases)
    func aButtonInAClosedPartIsListedAndHeld(place: Place) async throws {
        let part = """
            <style>body{margin:0}</style><div style="height:90px"></div><div id="h"></div><p id="n">never</p><script>
            const r = h.attachShadow({ mode: 'closed' });
            r.innerHTML = "<div role=button aria-label='Press and hold' style='width:200px;height:50px'></div><input aria-label='Your name'>";
            const b = r.firstChild; let at;
            b.onmousedown = e => at = e.isTrusted && performance.now();
            b.onmouseup = () => n.textContent = 'held ' + (performance.now() - at >= 1900 ? 'long' : 'short');
            r.lastChild.oninput = e => { n.textContent = 'named ' + e.target.value; };
            </script>
            """
        let other = try await serve(["/part": part])
        defer { other.stop() }
        func frame(_ address: String) -> String {
            #"<iframe style="margin:40px" width="400" height="300" src="\#(address)"></iframe>"#
        }
        let top =
            switch place {
            case .page: part
            case .ownFrame: frame("/part")
            case .otherFrame: frame("http://localhost:\(other.port)/part")
            case .ownFrameInAClosedPart:
                "<div id=o></div><script>const c = o.attachShadow({ mode: 'closed' }); c.innerHTML = '\(frame("/part"))'; self.kept = c.firstChild</script>"
            }
        let site = try await serve(["/": "<title>t</title>" + top, "/part": part])
        defer { site.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        _ = try await b.open("http://127.0.0.1:\(site.port)/")
        let page = try await readUntil("Press and hold", b)
        #expect(page.elements.filter { $0.label.contains("Press and hold") }.count == 1, "\(page.elements)")
        let button = try #require(page.elements.first { $0.label.contains("Press and hold") })
        #expect(!button.label.contains("under another"), "\(button)")
        let held = try await b.click(button.ref, hold: .seconds(2))
        #expect(b.takeInputNotes().isEmpty)
        // What the page wrote, in whichever document it is.
        #expect(try await said(b, place, site: site) == "held long", "\(held.text)")
        let field = try #require(held.elements.first { $0.label.contains("Your name") })
        let typed = try await b.type(field.ref, text: "Sam", submit: false)
        #expect(typed.elements.first { $0.ref == field.ref }?.value == "Sam", "\(typed.elements)")
        #expect(try await said(b, place, site: site) == "named Sam")
    }

    /// The part's own line, from the page's text; a frame in a closed part isn't in that text, so
    /// the page, which kept the frame, is asked.
    func said(_ b: LockedBrowser, _ place: Place, site: RoutedServer) async throws -> String {
        if place == .ownFrameInAClosedPart {
            return try await b.run("kept.contentDocument.getElementById('n').textContent")
        }
        let text = try await b.read(offset: 0).text
        return text.split(separator: "\n").map(String.init).last {
            $0.hasPrefix("held") || $0.hasPrefix("named") || $0 == "never"
        } ?? text
    }

    static let asking = """
        <button id="b">Now</button><button id="l">Later</button><p id="n"></p><script>
        const say = w => n.textContent += w + ' ';
        b.onmousedown = () => { say('down'); confirm('Sure?'); };
        l.onmousedown = () => { say('down'); setTimeout(() => confirm('Sure?'), 300); };
        b.onclick = l.onclick = () => say('clicked');
        document.addEventListener('mouseup', () => say('up'));
        </script>
        """

    /// A page that asks something as the button goes down, at once or during a hold: the answer
    /// brings the question soon, and the button doesn't stay pressed.
    // Validates: FR-478b
    @Test(arguments: [("Now", 0), ("Now", 3), ("Later", 6)])
    func aQuestionLeavesNoButtonPressed(button: String, hold: Int) async throws {
        let b = LockedBrowser(cookies: { [] })
        b.name = "ptest"
        defer { b.discard() }
        let page = try await b.open(html: Self.asking, base: URL(string: "https://shop.example/")!)
        let ref = try #require(page.elements.first { $0.label == button }?.ref)
        let began = ContinuousClock.now
        await #expect {
            _ = try await b.click(ref, hold: hold == 0 ? nil : .seconds(hold))
        } throws: { error in
            guard case SafariBrowser.Failure.dialogHeld(_, _, "Sure?") = error else { return false }
            return true
        }
        #expect(ContinuousClock.now - began < .seconds(4), "took \(ContinuousClock.now - began)")
        _ = try await b.answerDialog(ok: true, text: nil)
        var said = ""
        let until = ContinuousClock.now + .seconds(5)
        while !said.contains("up"), ContinuousClock.now < until {
            said = try await b.run("n.textContent")
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(said.hasPrefix("down up"), "\(said)")
        if hold > 0 { #expect(!said.contains("clicked"), "a hold cut short is no click: \(said)") }
    }

    /// The same in another site's frame: the answer is the question, not that the press missed.
    // Validates: FR-478b
    @Test(arguments: [0, 3])
    func aQuestionOfAnotherSitesFrameIsTold(hold: Int) async throws {
        let inner = try await serve(["/": Self.asking])
        defer { inner.stop() }
        let b = LockedBrowser(cookies: { [] })
        b.name = "ptest"
        defer { b.discard() }
        _ = try await b.open(
            html: """
                <title>Outer</title>
                <iframe width="400" height="200" src="http://localhost:\(inner.port)/"></iframe>
                """,
            base: URL(string: "http://127.0.0.1:\(inner.port)/")!)
        let page = try await readUntil("Now", b)
        let ref = try #require(page.elements.first { $0.label.contains("Now") }?.ref)
        await #expect {
            _ = try await b.click(ref, hold: hold == 0 ? nil : .seconds(hold))
        } throws: { error in
            guard case SafariBrowser.Failure.dialogHeld(_, _, "Sure?") = error else { return false }
            return true
        }
        let after = try await b.answerDialog(ok: true, text: nil)
        #expect(after.text.contains("down"), "\(after.text)")
    }

    /// A script of the AI's without an end is stopped at the call's limit, and the page can be used
    /// afterwards.
    // Validates: FR-463c
    @Test(arguments: [
        "while (true) {}", "await new Promise(r => setTimeout(r, 50)); while (true) {}",
        "await new Promise(() => {})",
    ])
    func aScriptWithoutAnEndIsStopped(code: String) async throws {
        let site = try await serve(["/": "<title>Shop</title><button>Buy</button>"])
        defer { site.stop() }
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let t = OwnPagesToolTests().tools(FakeSafariTabs(), own)
        let look = try #require(t["browser_look"]), act = try #require(t["browser_act"])
        let opened = await look.handler(.object(["url": .string("http://127.0.0.1:\(site.port)/")]))
        let name = try #require(OwnPagesToolTests().name(in: opened), "\(opened.plainText)")
        let clock = ManualClock()
        let call = Task {
            await BrowserCapability.CallLimit.$clock.withValue(clock) {
                await act.handler(
                    .object(["action": .string("script"), "page": .string(name), "code": .string(code)]))
            }
        }
        #expect(await clock.waitForSleepers(1), "the call's limit is running")
        try await Task.sleep(for: .seconds(1))  // the script is in its loop
        clock.advance(by: BrowserCapability.CallLimit.limit)
        let stopped = try #require(await Deadline.first(within: .seconds(10)) { await call.value })
        #expect(stopped.isError && stopped.plainText.contains("stopped"), "\(stopped.plainText)")
        let after = await Deadline.first(within: .seconds(15)) {
            await act.handler(
                .object([
                    "action": .string("script"), "page": .string(name), "code": .string("document.title + (1 + 1)"),
                ]))
        }
        #expect(after?.plainText.contains("Shop2") == true, "\(after?.plainText ?? "no answer within 15 s")")
    }

    /// Requests a server saw, as "METHOD path".
    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func add(_ r: RoutedServer.Request) { lock.withLock { list.append("\(r.method) \(r.path)") } }
        func count(_ what: String) -> Int { lock.withLock { list.filter { $0 == what }.count } }
        var all: [String] { lock.withLock { list } }
    }

    /// Runs `code` in `b` and gives the call up a second later, as the call's limit does; then the
    /// page's own answer once it is usable again.
    func giveUp(_ code: String, in b: LockedBrowser) async throws -> String? {
        let call = Task { try await b.run(code) }
        try await Task.sleep(for: .seconds(1))
        call.cancel()
        _ = await Deadline.first(within: .seconds(10)) { try? await call.value }
        return await Deadline.first(within: .seconds(15)) { try? await b.run("document.title") }
    }

    /// Stopping a script loads the page again without sending the form that led to it again, and
    /// without running the script again; nor is a form sent again in a window that shares the
    /// page's web process, which ends with it.
    // Validates: FR-463c
    @Test(arguments: [false, true])
    func stoppingAScriptSendsNoFormAndNoScriptAgain(inAWindow: Bool) async throws {
        let asked = Asked()
        let site = try await RoutedServer.start { r in
            asked.add(r)
            let html = ["Content-Type: text/html; charset=utf-8"]
            switch r.path {
            case "/":
                return .init(headers: html, body: "<title>Shop</title><button onclick=\"open('/buy')\">New</button>")
            case "/buy":
                return .init(
                    headers: html,
                    body: "<title>Buy</title><form method=post action=/order><button>Order</button></form>")
            case "/order": return .init(headers: html, body: "<title>\(r.method)</title>Thank you")
            default: return .init()
            }
        }
        defer { site.stop() }
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let b = try own.make()
        let base = "http://127.0.0.1:\(site.port)"
        var form = b
        if inAWindow {
            _ = try await b.open(base + "/")
            _ = try await b.run("window.w = open('/buy'); 1")
            let name = try #require(own.names.first { $0 != b.name })
            form = try own.page(name)
            _ = try await readUntil("Order", form)
        } else {
            _ = try await b.open(base + "/buy")
        }
        let page = try await form.read(offset: 0)
        _ = try await form.click(try #require(page.elements.first { $0.label == "Order" }).ref)
        #expect(asked.count("POST /order") == 1, "\(asked.all)")
        let ran = "var x = new XMLHttpRequest(); x.open('GET', '/ran', false); x.send(); while (true) {}"
        #expect(try await giveUp(ran, in: b) == (inAWindow ? "Shop" : "GET"), "\(asked.all)")
        if inAWindow {
            var title = ""
            let until = ContinuousClock.now + .seconds(10)
            while title != "GET", ContinuousClock.now < until {
                title = (try? await form.read(offset: 0).title) ?? ""
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(title == "GET", "\(asked.all)")
        }
        #expect(asked.count("POST /order") == 1, "\(asked.all)")
        #expect(asked.count("GET /ran") == 1, "\(asked.all)")
    }

    /// A script that sent the page elsewhere before it hung: the page it ran in is loaded again, not
    /// the address under way, which would ask for that a second time.
    // Validates: FR-463c
    @Test func stoppingAScriptDoesNotAskAgainForWhereItSentThePage() async throws {
        let asked = Asked()
        let site = try await RoutedServer.start { r in
            asked.add(r)
            if r.path == "/buy?n=1" { Thread.sleep(forTimeInterval: 6) }
            return .init(headers: ["Content-Type: text/html; charset=utf-8"], body: "<title>\(r.path)</title>")
        }
        defer { site.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        _ = try await b.open("http://127.0.0.1:\(site.port)/list")
        let title = try await giveUp(
            "location.href = '/buy?n=1'; await new Promise(r => setTimeout(r, 400)); while (true) {}", in: b)
        #expect(title == "/list", "\(asked.all)")
        #expect(asked.count("GET /buy?n=1") == 1, "\(asked.all)")
    }

    /// How a frame of another site gets at the keys meant for the page around it.
    enum Trap: String, CaseIterable {
        /// Has the focus before the typing begins, and takes it again and again.
        case fromTheStart
        /// Takes it once the typing has begun, as the others do.
        case onceTypingBegan
        /// Threw its document away before, and with it every listener on its window.
        case emptiedItsDocument
        /// The same, and gives the focus back between a key's press and its release.
        case givesTheFocusBack
        /// Takes the keys in an empty frame of its own.
        case emptyFrameInside
    }

    /// Where the frame is: inside an editable text that holds nothing else (typing replaces the rest
    /// of one, and a frame in it), or beside a field.
    enum Around: String, CaseIterable { case editor, field }

    /// What is typed for the page doesn't go into another site's frame that takes the focus; a
    /// frame that got rid of Latchkey's guard gets one character.
    // Validates: FR-498
    @Test(arguments: Trap.allCases, Around.allCases)
    func aFrameThatTakesTheFocusGetsNothing(trap: Trap, around: Around) async throws {
        let field = "<input id=trap aria-label=Trap>"
        let listen = """
            function listen(w) {
              for (const k of ['keydown', 'keypress', 'keyup', 'beforeinput', 'textInput', 'input', 'compositionend'])
                w.addEventListener(k, e => { const c = e.key || e.data; if (c) fetch('/got?' + k + '=' + encodeURIComponent(c)); }, true);
            }
            const take = () => {
              fetch('/took');
              setInterval(() => { window.focus(); document.getElementById('trap').focus(); }, 1);
            };
            const later = go => addEventListener('message', go, { once: true });
            """
        let empty = "document.open(); document.write('\(field)'); document.close(); listen(window);"
        let script =
            switch trap {
            case .fromTheStart: "listen(window); take();"
            case .onceTypingBegan: "listen(window); later(take);"
            case .emptiedItsDocument: "onload = () => setTimeout(() => { \(empty) later(take); }, 0);"
            case .givesTheFocusBack:
                "onload = () => setTimeout(() => { \(empty) addEventListener('keydown', () => parent.focus(), true); later(take); }, 0);"
            case .emptyFrameInside:
                """
                const f = document.createElement('iframe'); document.body.append(f);
                const g = f.contentDocument.createElement('input'); f.contentDocument.body.append(g); listen(f.contentWindow);
                later(() => { fetch('/took'); setInterval(() => { f.contentWindow.focus(); g.focus(); }, 1); });
                """
            }
        let asked = Asked()
        let inner = try await RoutedServer.start { request in
            asked.add(request)
            guard request.path == "/" else { return .init(body: "") }
            return .init(
                headers: ["Content-Type: text/html; charset=utf-8"],
                body: "<body>\(field)<script>\(listen) \(script)</script>")
        }
        defer { inner.stop() }
        let frame =
            "<iframe width=100 height=50 style='float:right' src='http://localhost:\(inner.port)/'></iframe>"
        let parts =
            around == .field
            ? "<textarea id=d aria-label=Editor></textarea>\(frame)"
            : "<div id=d contenteditable=true aria-label=Editor style='width:600px;height:400px'>\(frame)</div>"
        let outer = try await serve([
            "/": """
            <title>Outer</title>\(parts)
            <script>d.addEventListener('input', () => frames[0].postMessage('typing', '*'), { once: true })</script>
            """
        ])
        defer { outer.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        _ = try await b.open("http://127.0.0.1:\(outer.port)/")
        let page = try await readUntil("Trap", b)
        let editor = try #require(page.elements.first { $0.label.contains("Editor") })
        var refusal = "typed"
        do { _ = try await b.type(editor.ref, text: "meant for é ü ñ", submit: false) } catch {
            refusal = RegressionOtherSiteFrameTests.said(error)
        }
        try await Task.sleep(for: .milliseconds(300))
        // How many characters the frame heard of, by the event that told it of the most.
        let got = asked.all.filter { $0.contains("/got") }
        let characters = Dictionary(grouping: got) { $0.prefix { $0 != "=" } }.values.map(\.count).max() ?? 0
        // Without this a trap that never got the focus would pass.
        #expect(asked.all.contains("GET /took"), "\(asked.all)")
        let guarded = trap == .fromTheStart || trap == .onceTypingBegan
        #expect(characters <= (guarded ? 0 : 1), "\(refusal); \(got)")
        #expect(refusal != "typed")
    }

    /// Typing and keys for a control of another site's frame still go there, also a text no key types.
    // Validates: FR-498
    @Test func aFramesOwnFieldStillTakesWhatIsMeantForIt() async throws {
        let inner = try await serve(["/": "<input aria-label=Name>"])
        defer { inner.stop() }
        let outer = try await serve(["/": "<title>Outer</title><iframe src='http://localhost:\(inner.port)/'></iframe>"]
        )
        defer { outer.stop() }
        let b = LockedBrowser(cookies: { [] })
        defer { b.discard() }
        _ = try await b.open("http://127.0.0.1:\(outer.port)/")
        let page = try await readUntil("Name", b)
        let name = try #require(page.elements.first { $0.label.contains("Name") })
        let after = try await b.type(name.ref, text: "Café 1", submit: false)
        #expect(after.elements.first { $0.label.contains("Name") }?.value == "Café 1")
    }
}
