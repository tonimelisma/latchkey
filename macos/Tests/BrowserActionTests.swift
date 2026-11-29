import Foundation
import Testing
import WebKit

@testable import Latchkey

/// Spec 005 FR-433 to FR-439 (2026-11-05: "all the safari stuff"): keys, hover,
/// scrolling, lists, files into and out of the page, and the copy a picture is drawn from. The
/// page scripts run in a real WebKit view (the engine Safari uses); the tools run against the
/// stand-in Safari; real Safari is checked in the sandbox Mac (relay/e2e/sandbox-checks.md).
enum ActionPage {
    static let html = """
        <html><head><title>Actions</title>
        <style>#submenu { display: none; } #box { height: 80px; overflow: auto; } #box div { height: 900px; }
        #tall { height: 3000px; } #pic { display: none; }</style></head><body>
        <form id="f" onsubmit="document.title = 'sent:' + document.getElementById('name').value; return false;">
          <input id="name" placeholder="Name"><input id="other" placeholder="Other">
          <input id="pw" type="password">
        </form>
        <p id="keys">keys:</p>
        <select id="size"><option value="s">Small</option><option value="m">Medium</option><option value="l">Large</option></select>
        <select id="extras" multiple><option>Cheese</option><option>Ham</option><option>Olives</option></select>
        <button id="combo" role="combobox" aria-haspopup="listbox" aria-controls="colors"
          onclick="document.getElementById('colors').hidden = false">Pick a color</button>
        <ul id="colors" role="listbox" hidden>
          <li role="option" onclick="document.getElementById('picked').textContent = 'picked:red'">Red</li>
          <li role="option" onclick="document.getElementById('picked').textContent = 'picked:blue'">Blue</li>
        </ul>
        <p id="picked">picked:</p>
        <div id="menu" aria-haspopup="true" onmouseenter="document.getElementById('submenu').style.display = 'block'">Products</div>
        <div id="submenu"><a href="#p">Hidden product</a></div>
        <div id="box"><div>Inside the box</div></div>
        <button id="pick" onclick="document.getElementById('pic').click()">Upload a photo</button>
        <input id="pic" type="file">
        <label>Attach <input id="file" type="file" multiple></label>
        <p id="filelog">files:</p>
        <div id="drop" role="button">Drop here</div>
        <p id="droplog">dropped:</p>
        <a id="blob" href="#" download="made.txt">Save made</a>
        <a id="data" href="data:text/plain;base64,aGVsbG8=" download="hello.txt">Save data</a>
        <div id="tall">Tall</div>
        <script>
          document.addEventListener('keydown', function (e) { document.getElementById('keys').textContent += ' ' + e.key; });
          ['file', 'pic'].forEach(function (id) {
            document.getElementById(id).addEventListener('change', function (e) {
              Array.prototype.forEach.call(e.target.files, function (f) {
                f.text().then(function (t) { document.getElementById('filelog').textContent += ' ' + f.name + '=' + t; });
              });
            });
          });
          var drop = document.getElementById('drop');
          drop.addEventListener('dragover', function (e) { e.preventDefault(); });
          drop.addEventListener('drop', function (e) {
            e.preventDefault();
            document.getElementById('droplog').textContent += ' ' + e.dataTransfer.files[0].name;
          });
          document.getElementById('blob').href = URL.createObjectURL(new Blob(['made by the page'], { type: 'text/plain' }));
        </script>
        </body></html>
        """
}

@MainActor @Suite(.serialized) struct PageActionScriptTests {
    func page() async throws -> (TestPage, PageScripts.Page) {
        let p = TestPage()
        try await p.load(ActionPage.html)
        return (p, try PageScripts.decode(try await p.run(PageScripts.read(offset: 0))))
    }

    func ref(_ r: PageScripts.Page, _ kind: String, _ label: String) throws -> String {
        try #require(
            r.elements.first { $0.kind.hasPrefix(kind) && $0.label.contains(label) }?.ref,
            "\(kind) \(label) not in: \(r.elements.map { "[\($0.ref) \($0.kind): \($0.label)]" }.joined(separator: " "))"
        )
    }

    /// The parts after "ok" and a tab.
    func detail(_ answer: String) throws -> String { try SafariBrowser.detail(answer, ref: "") }

    // Validates: FR-435, FR-437
    @Test func readListsHiddenFileFieldsPopupsAndScrollingParts() async throws {
        let (_, r) = try await page()
        let pic = try #require(r.elements.first { $0.kind == "field:file" && $0.label.contains("hidden file field") })
        #expect(!pic.ref.isEmpty, "a file field the page hides behind its own button is listed")
        #expect(r.elements.contains { $0.kind == "field:file" && $0.label.contains("Attach") }, "labelled by its label")
        #expect(r.elements.contains { $0.kind == "combobox" && $0.label == "Pick a color" })
        #expect(r.elements.contains { $0.kind == "div" && $0.label == "Products" }, "a menu that opens on hover")
        #expect(r.elements.contains { $0.kind == "scrollable" && $0.label.contains("Inside the box") })
    }

    // Validates: FR-433
    @Test func keysTypeSendMoveTheFocusAndReachThePage() async throws {
        let (p, r) = try await page()
        let name = try ref(r, "field:text", "Name")
        let keys = try ["o", "k", "Enter"].map(PageScripts.Key.init)
        let did = try detail(try await p.run(PageScripts.keys(keys, ref: name)))
        #expect(did.contains("Enter: sent the form"), "\(did)")
        #expect(try await p.run("document.title") == "sent:ok")
        #expect(try await p.run("document.getElementById('keys').textContent") == "keys: o k Enter")
        let tab = try detail(try await p.run(PageScripts.keys([try PageScripts.Key("Tab")], ref: name)))
        #expect(tab.contains("moved the focus"), "\(tab)")
        #expect(try await p.run("document.activeElement.id") == "other")
        _ = try await p.run(PageScripts.keys(try ["cmd+a", "Backspace"].map(PageScripts.Key.init), ref: name))
        #expect(try await p.run("document.getElementById('name').value") == "")
        let size = try ref(r, "choice", "Small")
        _ = try await p.run(PageScripts.keys([try PageScripts.Key("ArrowDown")], ref: size))
        #expect(try await p.run("document.getElementById('size').value") == "m", "an arrow changes a list's choice")
        _ = try await p.run(PageScripts.keys([try PageScripts.Key("Escape")], ref: nil))
        #expect(try await p.run("document.getElementById('keys').textContent").hasSuffix("Escape"))
        #expect(try await p.run(PageScripts.keys([try PageScripts.Key("Enter")], ref: "e999")) == "missing")
    }

    // Validates: FR-433
    @Test func keyNames() throws {
        #expect(try PageScripts.Key("Return").key == "Enter")
        #expect(try PageScripts.Key("esc").key == "Escape")
        let s = try PageScripts.Key("cmd+shift+z")
        #expect(s.key == "Z" && s.meta && s.shift && !s.ctrl)
        #expect(try PageScripts.Key("ctrl++").key == "+")
        #expect(try PageScripts.Key("arrow_down").key == "ArrowDown")
        #expect(throws: PageScripts.Key.Unknown.self) { try PageScripts.Key("hyper+a") }
        #expect(throws: PageScripts.Key.Unknown.self) { try PageScripts.Key("Launch") }
    }

    // Validates: FR-434
    @Test func hoverOpensAMenuThatOpensOnHover() async throws {
        let (p, r) = try await page()
        let shown = try detail(try await p.run(PageScripts.hover(try ref(r, "div", "Products"))))
        #expect((Int(shown) ?? 0) > 0)
        #expect(try await p.run("getComputedStyle(document.getElementById('submenu')).display") == "block")
    }

    /// A click presses as a mouse does, down and up at the element's centre, then clicks once:
    /// Gmail's "Create filter" acts on the press, not on click alone (2026-11-16).
    // Validates: FR-402
    @Test func clickPressesDownAndUpThenClicksOnce() async throws {
        let p = TestPage()
        try await p.load(
            """
            <html><body><div id="b" role="button" style="margin:40px;width:100px;height:30px">Create filter</div>
            <p id="log"></p><script>
            var b = document.getElementById('b'), log = [];
            ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click'].forEach(function (k) {
              b.addEventListener(k, function (ev) {
                var r = b.getBoundingClientRect();
                var inside = ev.clientX > r.left && ev.clientX < r.right && ev.clientY > r.top && ev.clientY < r.bottom;
                log.push(k + (k === 'click' || inside ? '' : '@outside'));
                document.getElementById('log').textContent = log.join(',');
              });
            });
            </script></body></html>
            """)
        let r = try PageScripts.decode(try await p.run(PageScripts.read(offset: 0)))
        _ = try await p.run(PageScripts.click(try ref(r, "button", "Create filter")))
        #expect(
            try await p.run("document.getElementById('log').textContent")
                == "pointerdown,mousedown,pointerup,mouseup,click")
    }

    /// Gmail draws its filter form twice, one copy exactly over the other, and only the copy on
    /// top answers (2026-11-16): the one underneath is marked, and a click on it reaches the top.
    @Test func aCopyDrawnOverAnotherTakesTheClick() async throws {
        let p = TestPage()
        try await p.load(
            """
            <html><body>
            <div role="button" id="under" style="position:absolute;left:40px;top:40px;width:120px;height:30px">Create filter</div>
            <div style="position:absolute;left:0;top:0;width:300px;height:200px;background:#fff">
              <div role="button" id="top" style="position:absolute;left:40px;top:40px;width:120px;height:30px"
                onpointerdown="document.title = 'pressed'">Create filter</div></div>
            </body></html>
            """)
        let r = try PageScripts.decode(try await p.run(PageScripts.read(offset: 0)))
        let under = try #require(r.elements.first { $0.label.contains("under another element") })
        #expect(r.elements.filter { $0.label == "Create filter" }.count == 1)
        _ = try await p.run(PageScripts.click(under.ref))
        #expect(try await p.run("document.title") == "pressed")
    }

    /// Safari's route for scripts (2026-11-16): where the page's policy forbids eval (GitHub,
    /// Google Cloud console), custom() says so and the script runs as spliced code started by
    /// startAsync and collected by asyncResult; await works the same way.
    // Validates: FR-470
    @Test func scriptsRunWhereThePageForbidsEval() async throws {
        let p = TestPage()
        try await p.load(
            """
            <html><head><meta http-equiv="Content-Security-Policy" content="script-src 'self'"></head>
            <body><p id='p'>strict</p></body></html>
            """)
        #expect(PageScripts.evalRefused(try await p.run(PageScripts.custom("document.title"))))
        func async(_ code: String) async throws -> String {
            let id = UUID().uuidString
            for body in PageScripts.asyncBodies(code) {
                guard (try? await p.run(PageScripts.startAsync(id: id, body: body))) == "started" else { continue }
                for _ in 0..<50 {
                    let r = try await p.run(PageScripts.asyncResult(id: id))
                    if r != "running" { return r }
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
            return "never started"
        }
        #expect(try await async("document.getElementById('p').textContent") == #"{"state":"done","value":"strict"}"#)
        #expect(try await async("await Promise.resolve(2) * 21") == #"{"state":"done","value":"42"}"#)
        #expect(try await async("const a = 1; return a + 1") == #"{"state":"done","value":"2"}"#)
        #expect(try await async("throw new Error('nope')").contains("nope"))
        // 2026-11-22: an async arrow's own return no longer hides the value of the call around it,
        // and statements with await give the last one's value.
        #expect(
            try await async("(async () => { await 0; return 'inner'; })()") == #"{"state":"done","value":"inner"}"#)
        #expect(
            try await async("const a = await Promise.resolve(1);\na + 1") == #"{"state":"done","value":"2"}"#)
    }

    /// Only bodies JavaScriptCore's syntax check takes are tried, so Safari never runs one that
    /// fails to start ("The variable theAnswer is not defined", 2026-11-22).
    // Validates: FR-470
    @Test func onlyValidBodiesAreTried() {
        #expect(PageScripts.asyncBodies("const a = 1; return a") == ["const a = 1; return a"])
        #expect(
            PageScripts.asyncBodies("(async () => { return 1 })()").first
                == "return (\n(async () => { return 1 })()\n);")
        #expect(PageScripts.asyncBodies("document.title").count >= 1)
        #expect(PageScripts.asyncBodies("this is not ) javascript") == ["this is not ) javascript"])
    }

    /// 2026-11-22: a link without an address that a script makes a button (Bank A's Sign Off), and
    /// the fields of a same-site frame (Bank B's sign-in form) are listed and can be typed into;
    /// a bare anchor isn't listed.
    // Validates: FR-472
    @Test func hreflessLinksAndSameSiteFramesAreListed() async throws {
        let p = TestPage()
        try await p.load(
            """
            <html><body><a id='off' onclick='document.title="off"'>Sign Off</a><a name='top'></a>
            <iframe srcdoc="<html><body><p>Sign in</p><input name='user' placeholder='User ID'></body></html>"></iframe>
            </body></html>
            """)
        for _ in 0..<50 {
            let ready = try? await p.run(
                "document.querySelector('iframe').contentDocument.querySelector('input') ? 'y' : 'n'")
            if ready == "y" { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let r = try PageScripts.decode(try await p.run(PageScripts.read(offset: 0)))
        #expect(r.elements.contains { $0.label == "Sign Off" && $0.kind == "link" })
        #expect(r.elements.filter { $0.kind == "link" }.count == 1, "the bare anchor stays out")
        let user = try #require(r.elements.first { $0.label == "User ID" }?.ref)
        #expect(r.text.contains("Sign in"), "the frame's text too")
        _ = try await p.run(PageScripts.type(user, text: "sam", submit: false))
        let typed = try await p.run("document.querySelector('iframe').contentDocument.querySelector('input').value")
        #expect(typed == "sam")
    }

    /// What an opened menu shows is listed before the rest, so the cap never hides it (Etsy's
    /// "You" menu, 2026-11-22).
    // Validates: FR-472
    @Test func anOpenMenusItemsComeFirst() async throws {
        let p = TestPage()
        let many = (0..<420).map { "<a href='#l\($0)'>link \($0)</a>" }.joined()
        let menu =
            "<button aria-expanded='true' aria-controls='m'>You</button>"
            + "<ul id='m'><li><a href='/logout'>Sign out</a></li></ul>"
        try await p.load("<html><body>\(many)\(menu)</body></html>")
        let r = try PageScripts.decode(try await p.run(PageScripts.read(offset: 0)))
        #expect(r.elements.first?.label == "Sign out")
        #expect(r.elements.count == 400 && r.unlisted > 0)
        #expect(PageScripts.answer(r).contains("more not listed"), "says how many more weren't listed")
    }

    /// In a tab of Claude's own, a link that would open a new tab opens in this one (Costco,
    /// feedback report 2026-11-17); in the owner's tabs it is left alone.
    @Test func aNewTabLinkStaysInClaudesTab() async throws {
        let p = TestPage()
        try await p.load("<html><body><a id='n' href='#moved' target='_blank'>Orders</a></body></html>")
        let r = try PageScripts.decode(try await p.run(PageScripts.read(offset: 0)))
        let ref = try #require(r.elements.first { $0.label == "Orders" }?.ref)
        _ = try await p.run(PageScripts.click(ref, sameTab: false))
        #expect(try await p.run("location.hash") == "", "the owner's tab: a new tab, as the page wants")
        _ = try await p.run(PageScripts.click(ref, sameTab: true))
        #expect(try await p.run("location.hash") == "#moved")
        #expect(try await p.run("document.getElementById('n').getAttribute('target')") == "_blank", "put back")
    }

    /// A click the page ignores is told apart from one that changed it (2026-11-16).
    @Test func aClickThatChangesNothingIsToldApart() async throws {
        let p = TestPage()
        try await p.load(
            """
            <html><body><button id="dead">Dead</button>
            <button id="live" onclick="document.getElementById('out').textContent = 'done'">Live</button>
            <label><input type="checkbox" id="c">Delete it</label><p id="out"></p></body></html>
            """)
        func read() async throws -> PageScripts.Page {
            try PageScripts.decode(try await p.run(PageScripts.read(offset: 0)))
        }
        for (label, changes) in [("Dead", false), ("Live", true), ("Delete it", true)] {
            let before = try await read()
            let ref = try #require(before.elements.first { $0.label.contains(label) }?.ref)
            _ = try await p.run(PageScripts.click(ref))
            #expect(PageScripts.unchanged(before, try await read()) == !changes, "\(label)")
        }
    }

    // Validates: FR-435
    @Test func scrollsThePageAndAPartOfIt() async throws {
        let (p, r) = try await page()
        let down = try JSONDecoder().decode(
            PageScripts.ScrollPosition.self,
            from: Data(try detail(try await p.run(PageScripts.scroll(nil, direction: "down", amount: 400))).utf8))
        #expect(down.y == 400 && !down.element && down.moved)
        #expect(down.said.contains("400 of"))
        let box = try JSONDecoder().decode(
            PageScripts.ScrollPosition.self,
            from: Data(
                try detail(
                    try await p.run(
                        PageScripts.scroll(try ref(r, "scrollable", "Inside"), direction: "bottom", amount: nil))
                ).utf8))
        #expect(box.element && box.y == box.maxY && box.y > 0)
        #expect(box.said.contains("at the bottom"))
        let top = try detail(try await p.run(PageScripts.scroll(nil, direction: "top", amount: nil)))
        #expect(top.contains("\"y\":0"))
    }

    // Validates: FR-436
    @Test func choosesFromListsAndSaysWhatAListHas() async throws {
        let (p, r) = try await page()
        #expect(
            try detail(try await p.run(PageScripts.choose(try ref(r, "choice", "Small"), options: ["Large"])))
                == "[\"Large\"]")
        #expect(try await p.run("document.getElementById('size').value") == "l")
        let two = try detail(
            try await p.run(PageScripts.choose(try ref(r, "choice", "Cheese"), options: ["Cheese", "Olives"])))
        #expect(two == "[\"Cheese\",\"Olives\"]")
        _ = try await p.run(PageScripts.choose(try ref(r, "combobox", "Pick"), options: ["Blue"]))
        #expect(try await p.run("document.getElementById('picked').textContent") == "picked:blue")
        let none = try await p.run(PageScripts.choose(try ref(r, "choice", "Small"), options: ["Purple"]))
        #expect(throws: SafariBrowser.Failure.self) { try SafariBrowser.detail(none, ref: "e1") }
        #expect(none.hasPrefix("nooption\t") && none.contains("Medium"))
    }

    /// A list is named by its label, else by its options' texts (WebKit on macOS 26 gives a list no
    /// text of its own); what a person sees as something to click is listed as "clickable", with
    /// the state its class names show. Both browsers list the same.
    // Validates: FR-486, FR-486a
    @Test func listsAreNamedAndWhatLooksClickableIsListed() async throws {
        let html = """
            <html><body>
            <label for="size">Size</label><select id="size"><option>Small</option><option>Large</option></select>
            <select id="bare"><option>Red</option><option>Blue</option></select>
            <div id="card" onclick="document.title = 'card'" style="width:120px;height:30px">Gift card</div>
            <div class="plan plan--active" style="cursor:pointer;width:120px;height:30px"><span>Monthly</span></div>
            <p>Plain words</p>
            </body></html>
            """
        let p = TestPage()
        try await p.load(html)
        let safari = try PageScripts.decode(try await p.run(PageScripts.read(offset: 0)))
        let own = LockedBrowser(cookies: { [] })
        defer { own.discard() }
        let mine = try await own.open(html: html, base: URL(string: "https://shop.example.com/")!)
        for (which, r) in [("Safari's", safari), ("Latchkey's own", mine)] {
            let lists = r.elements.filter { $0.kind == "choice" }.map(\.label)
            #expect(lists.contains("Size"), "\(which): \(lists)")
            #expect(lists.contains("Red Blue"), "\(which): \(lists)")
            #expect(r.elements.first { $0.label == "Gift card" }?.kind == "clickable", "\(which): \(r.elements)")
            let plan = r.elements.filter { $0.label == "Monthly" }
            #expect(plan.count == 1 && plan.first?.kind == "clickable", "\(which): \(r.elements)")
            #expect(plan.first?.state == "active", "\(which): \(r.elements)")
            #expect(!r.elements.contains { $0.label == "Plain words" }, "\(which)")
        }
    }

    // Validates: FR-437
    @Test func attachesFilesToAFieldAHiddenFieldAndADropPlace() async throws {
        let (p, r) = try await page()
        let a = PageScripts.Attachment(name: "a.txt", type: "text/plain", data: Data("one".utf8))
        let b = PageScripts.Attachment(name: "b.txt", type: "text/plain", data: Data("two".utf8))
        #expect(
            try detail(try await p.run(PageScripts.attach(try ref(r, "field:file", "Attach"), files: [a, b])))
                == "[\"field\",2]")
        let hidden = try #require(r.elements.first { $0.label.contains("hidden file field") }).ref
        #expect(try await p.run(PageScripts.attach(hidden, files: [a, b])) == "single", "one file only")
        _ = try await p.run(PageScripts.attach(hidden, files: [b]))
        #expect(try await p.run(PageScripts.attach(try ref(r, "button", "Drop"), files: [a])).contains("dropped"))
        var log = ""
        for _ in 0..<50 where !log.contains("b.txt=two") {
            try await Task.sleep(for: .milliseconds(20))
            log = try await p.run("document.getElementById('filelog').textContent")
        }
        #expect(log.contains("a.txt=one") && log.contains("b.txt=two"), "\(log)")
        #expect(try await p.run("document.getElementById('droplog').textContent") == "dropped: a.txt")
        #expect(try await p.run(PageScripts.attach(try ref(r, "field:text", "Name"), files: [a])) == "notfile")
    }

    // Validates: FR-438
    @Test func fetchesAFileThePageMadeOrALinkNames() async throws {
        let (p, r) = try await page()
        for (label, name, text) in [("Save made", "made.txt", "made by the page"), ("Save data", "hello.txt", "hello")]
        {
            let start = try PageScripts.DownloadStart.decode(
                try detail(
                    try await p.run(
                        PageScripts.startDownload(ref: try ref(r, "link", label), url: nil, limit: 1_000_000))))
            #expect(start.suggested == name)
            var f = PageScripts.Fetched(state: "running")
            for _ in 0..<100 where f.state == "running" {
                try await Task.sleep(for: .milliseconds(20))
                f = try PageScripts.Fetched.decode(try await p.run(PageScripts.takeDownload))
            }
            #expect(f.state == "done", "\(label): \(f.state) \(f.error ?? "")")
            #expect(Data(base64Encoded: f.b64 ?? "").map { String(decoding: $0, as: UTF8.self) } == text)
            #expect(
                try PageScripts.Fetched.decode(try await p.run(PageScripts.takeDownload)).state == "none", "taken once")
        }
        let tooBig = try PageScripts.DownloadStart.decode(
            try detail(
                try await p.run(PageScripts.startDownload(ref: try ref(r, "link", "Save made"), url: nil, limit: 3))))
        #expect(tooBig.address.hasPrefix("blob:"))
        var f = PageScripts.Fetched(state: "running")
        for _ in 0..<100 where f.state == "running" {
            try await Task.sleep(for: .milliseconds(20))
            f = try PageScripts.Fetched.decode(try await p.run(PageScripts.takeDownload))
        }
        #expect(f.state == "toobig")
    }

    /// The copy a picture is drawn from holds what fields hold now, never a password, and no
    /// script of the page's (FR-439, FR-410).
    // Validates: FR-439, FR-410
    @Test func thePictureCopyIsThePageAsItIsWithoutSecretsOrScripts() async throws {
        let (p, _) = try await page()
        _ = try await p.run(
            "document.getElementById('name').value = 'typed'; document.getElementById('pw').value = 'hunter2'; document.getElementById('size').value = 'l'; 1"
        )
        let copy = try PageScripts.PictureCopy.decode(try await p.run(PageScripts.pictureCopy(limit: 1_000_000)))
        #expect(copy.html.contains("value=\"typed\""))
        #expect(!copy.html.contains("hunter2"))
        #expect(!copy.html.contains("<script>") && copy.html.contains("script-src 'none'"))
        #expect(copy.html.contains("<option value=\"l\" selected"))
        #expect(copy.url == "https://shop.example.com/" && !copy.cut)
    }
}

/// The same actions in Latchkey's own browser, used while the Mac is locked (FR-420).
@MainActor @Suite struct LockedBrowserActionTests {
    let base = URL(string: "https://test.example/")!

    /// An app that draws its page after "finished loading" (Gmail said "Loading..." on the first
    /// read, 2026-11-16) is read once it has drawn it, and a click that changes the page later
    /// is read with the change.
    @Test func aPageIsReadOnceItStopsChanging() async throws {
        let b = LockedBrowser()
        defer { b.discard() }
        let r = try await b.open(
            html: """
                <html><body><p>Loading...</p><script>
                setTimeout(function () { document.body.innerHTML = '<p>Inbox drawn</p><button onclick="setTimeout(function () { document.body.insertAdjacentHTML(\\'beforeend\\', \\'<p>Next step</p>\\'); }, 600)">Go</button>'; }, 700);
                </script></body></html>
                """, base: base)
        #expect(r.text.contains("Inbox drawn"))
        let go = try #require(r.elements.first { $0.label == "Go" }?.ref)
        let after = try await b.click(go)
        #expect(after.text.contains("Next step"))
    }

    /// A link whose handler cancels the click is not followed (2026-11-16: Latchkey went to its
    /// address itself, so the page changed and "nothing changed" was never said).
    @Test func aCancelledLinkIsNotFollowed() async throws {
        let b = LockedBrowser()
        defer { b.discard() }
        let r = try await b.open(
            html: "<html><body><a href='#gone' onclick='return false'>Inert</a> <a href='#here'>Live</a></body></html>",
            base: base)
        let inert = try #require(r.elements.first { $0.label == "Inert" }?.ref)
        let live = try #require(r.elements.first { $0.label == "Live" }?.ref)
        #expect(try await b.click(inert).url == base.absoluteString)
        #expect(try await b.click(live).url.hasSuffix("#here"))
    }

    /// Scripts with await, and errors in the page's own words (2026-11-16: both came back as
    /// "A JavaScript exception occurred").
    // Validates: FR-402
    @Test func scriptsAwaitAndSayWhatFailed() async throws {
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: "<html><body><p id='p'>hi</p></body></html>", base: base)
        #expect(try await b.run("await new Promise(r => setTimeout(r, 50)); 'waited'") == "waited")
        #expect(try await b.run("await Promise.resolve(41) + 1") == "42")
        #expect(try await b.run("const t = await Promise.resolve('x'); return t + 'y'") == "xy")
        #expect(try await b.run("document.getElementById('p').textContent") == "hi")
        await #expect {
            try await b.run("throw new Error('lk-check-boom')")
        } throws: { "\($0)".contains("lk-check-boom") }
        await #expect {
            try await b.run("await Promise.reject(new Error('lk-async-boom'))")
        } throws: { "\($0)".contains("lk-async-boom") }
    }

    // Validates: FR-420, FR-440, FR-481
    @Test func everyActionWorksInLatchkeysOwnBrowser() async throws {
        let b = LockedBrowser()
        defer { b.discard() }
        let r = try await b.open(html: ActionPage.html, base: base)
        func ref(_ kind: String, _ label: String) throws -> String {
            try #require(
                r.elements.first { $0.kind.hasPrefix(kind) && $0.label.contains(label) }?.ref,
                "\(kind) \(label) not in: \(r.elements.map { "[\($0.ref) \($0.kind): \($0.label)]" }.joined(separator: " "))"
            )
        }
        // Real keys (spec 005 FR-481): Enter in a form of several fields and no send button sends
        // nothing in a browser (no implicit submission), as for a person; the keys reach the field.
        let typed = try await b.press(
            try ["h", "i", "Enter"].map(PageScripts.Key.init), ref: try ref("field:text", "Name"))
        #expect(try await b.run("document.getElementById('name').value") == "hi", "\(typed.detail)")
        let chose = try await b.choose(try ref("choice", "Small"), options: ["Medium"])
        #expect(chose.detail == "[\"Medium\"]")
        let hovered = try await b.hover(try ref("div", "Products"))
        #expect(hovered.page.elements.contains { $0.label == "Hidden product" })
        let scrolled = try await b.scroll(nil, direction: "down", amount: 300)
        #expect(scrolled.detail.contains("\"y\":300"))
        let attached = try await b.attach(
            try ref("field:file", "Attach"), files: [.init(name: "x.txt", type: "text/plain", data: Data("x".utf8))])
        #expect(attached.detail == "[\"field\",1]")
        let got = try await b.fetchFile(ref: try ref("link", "Save made"), url: nil, maxBytes: 1_000_000)
        #expect(got.fetched.state == "done" && got.suggested == "made.txt")
        do {
            _ = try await b.choose(try ref("choice", "Small"), options: ["Purple"])
            Issue.record("an option that isn't there")
        } catch SafariBrowser.Failure.noOption(let said) {
            #expect(said.contains("Large"))
        }
    }

    /// FR-439: a picture drawn from the copy of a page, with no screen.
    // Validates: FR-439
    @Test func drawsAPictureFromAPageCopy() async throws {
        let html =
            "<!DOCTYPE html><html><head><title>T</title></head><body style='background:#c00'><h1>Drawn</h1><input value='kept'></body></html>"
        let copy = PageScripts.PictureCopy(
            url: "https://test.example/", title: "T", width: 800, height: 600, x: 0, y: 0, cut: false, html: html)
        let image = try await LockedBrowser.draw(copy)
        #expect(image.data.count > 1_000)
        #expect(["image/png", "image/jpeg"].contains(image.mimeType))
        await #expect(throws: SafariBrowser.Failure.self) {
            _ = try await LockedBrowser.draw(
                PageScripts.PictureCopy(
                    url: "file:///etc/", title: "", width: 1, height: 1, x: 0, y: 0, cut: false, html: html))
        }
    }
}

/// Saving files and reading files to attach (FR-437, FR-438), in folders of the test's own.
@Suite struct BrowserDownloadTests {
    func folder() throws -> URL {
        let f = FileManager.default.temporaryDirectory.appending(path: "latchkey-downloads-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }

    // Validates: FR-438
    @Test func namesComeFromTheServerTheLinkOrTheAddress() {
        #expect(
            BrowserDownloads.name(
                disposition: "attachment; filename=\"plain.pdf\"; filename*=UTF-8''r%C3%A9sum%C3%A9.pdf",
                suggested: "x",
                address: "https://a.example/b", type: nil) == "résumé.pdf")
        #expect(
            BrowserDownloads.name(
                disposition: "attachment; filename=\"report.csv\"", suggested: nil, address: "https://a.example/b",
                type: nil) == "report.csv")
        #expect(
            BrowserDownloads.name(disposition: nil, suggested: "mine.txt", address: "https://a.example/b", type: nil)
                == "mine.txt")
        #expect(
            BrowserDownloads.name(
                disposition: nil, suggested: "", address: "https://a.example/files/Q3%20report.pdf", type: nil)
                == "Q3 report.pdf")
        #expect(
            BrowserDownloads.name(
                disposition: nil, suggested: nil, address: "https://a.example/", type: "application/pdf")
                == "download.pdf")
        // A name can't leave the folder or hide itself.
        let sneaky = BrowserDownloads.name(
            disposition: "attachment; filename=\"../../.zshrc\"", suggested: nil, address: "https://a.example/",
            type: nil)
        #expect(!sneaky.contains("/") && !sneaky.hasPrefix("."))
        #expect(BrowserDownloads.clean(String(repeating: "a", count: 300) + ".pdf").count == 200)
    }

    // Validates: FR-438
    @Test func savesNeverOverAnotherFileAndMarksItDownloaded() throws {
        let f = try folder()
        defer { try? FileManager.default.removeItem(at: f) }
        let one = try BrowserDownloads.save(Data("1".utf8), name: "a.txt", from: "https://a.example/a.txt", in: f)
        let two = try BrowserDownloads.save(Data("2".utf8), name: "a.txt", from: "https://a.example/a.txt", in: f)
        #expect(one.lastPathComponent == "a.txt" && two.lastPathComponent == "a 2.txt")
        #expect(try String(contentsOf: one, encoding: .utf8) == "1")
        #expect(getxattr(two.path, "com.apple.quarantine", nil, 0, 0, 0) > 0, "marked as downloaded from the web")
    }

    // Validates: FR-437
    @Test func attachmentsAreFilesOfTheMac() throws {
        let f = try folder()
        defer { try? FileManager.default.removeItem(at: f) }
        let file = f.appending(path: "photo.png")
        try Data([1, 2, 3]).write(to: file)
        let got = try BrowserDownloads.attachments([file.path])
        #expect(got == [PageScripts.Attachment(name: "photo.png", type: "image/png", data: Data([1, 2, 3]))])
        #expect(throws: SafariBrowser.Failure.self) { try BrowserDownloads.attachments([f.path]) }
        #expect(throws: SafariBrowser.Failure.self) {
            try BrowserDownloads.attachments([f.appending(path: "none").path])
        }
        #expect(throws: SafariBrowser.Failure.self) { try BrowserDownloads.attachments([file.path], limit: 2) }
    }

    /// A long script (a file Claude attaches) goes to Safari through a file only this user can
    /// read, removed right after.
    @Test func longScriptsTravelThroughAFile() throws {
        let short = try SafariBrowser.ScriptFile("1")
        #expect(short.argument == "1")
        let long = try SafariBrowser.ScriptFile(String(repeating: "x", count: SafariBrowser.argumentLimit + 1))
        #expect(long.argument.hasPrefix(SafariBrowser.fileMark))
        let path = String(long.argument.dropFirst(SafariBrowser.fileMark.count))
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        long.remove()
        #expect(!FileManager.default.fileExists(atPath: path))
    }
}

/// Answers the download scripts like Safari, in the owner's tab 10.2: the start, then the file once.
final class DownloadSafari: ScriptRunner, @unchecked Sendable {
    let fake = FakeSafariTabs()
    var fetched =
        #"{"state":"done","status":200,"type":"text/plain","disposition":"attachment; filename=\"r.txt\"","final":"https://shop.example.com/r","size":2,"b64":"aGk="}"#

    func run(_ script: String, _ args: [String]) async throws -> String {
        let answered = try await fake.run(script, args)  // the tab's checks and mark, as in Safari
        guard script == SafariBrowser.Script.tabJavaScript, args.count > 5 else { return answered }
        let answer: String
        if args[5].contains("__latchkeyDownload', { value") {
            answer = "ok\t{\"address\":\"https://shop.example.com/r\",\"suggested\":\"\"}"
        } else if args[5].contains("var j = window.__latchkeyDownload") {
            answer = fetched
        } else {
            return answered
        }
        let run = String(data: try JSONEncoder().encode([answer, "\"\""]), encoding: .utf8)!
        return "https://news.example.com/\n\"\"\n[]\n" + run
    }
}

@MainActor @Suite struct BrowserActionToolTests {
    func tools(_ runner: any ScriptRunner) -> [String: ToolEntry] {
        let b = SafariBrowser(scripts: runner)
        let pages = OwnPages(cookies: { [] })
        let all =
            BrowserCapability.readTools(browser: b, own: pages) + BrowserCapability.writeTools(browser: b, own: pages)
        return Dictionary(uniqueKeysWithValues: all.map { ($0.tool.name, $0) })
    }

    // Validates: FR-408, FR-440
    @Test func browserActTakesTheNewActions() async throws {
        let fake = FakeSafariTabs()
        let t = tools(fake)
        let act = try #require(t["browser_act"])
        let tab: JSONValue = .string("10.2")
        let calls: [[String: JSONValue]] = [
            ["action": .string("key"), "keys": .string("Tab Enter"), "tab": tab],
            ["action": .string("hover"), "ref": .string("e1"), "tab": tab],
            ["action": .string("scroll"), "direction": .string("down"), "tab": tab],
            ["action": .string("select"), "ref": .string("e1"), "options": .array([.string("Large")]), "tab": tab],
        ]
        for args in calls {
            let r = await act.handler(.object(args))
            #expect(!r.isError, "\(args): \(r.content.jsonText)")
            #expect(r.activity != nil, "FR-408: \(args)")
        }
        #expect(fake.userWindow.current == 1, "the owner's front tab stays in front")
        #expect(fake.windows[0].tabs[0].scriptsRun == 0, "and nothing ran in it")
        let badKey = await act.handler(.object(["action": .string("key"), "keys": .string("hyper+q"), "tab": tab]))
        #expect(badKey.isError && badKey.content.jsonText.contains("doesn't know the key"))
        let noFile = await act.handler(
            .object([
                "action": .string("upload"), "ref": .string("e1"), "tab": tab,
                "paths": .array([.string("/nonexistent/latchkey-test-file")]),
            ]))
        #expect(noFile.isError && noFile.content.jsonText.contains("no file"))
        let badDir = await act.handler(
            .object(["action": .string("scroll"), "direction": .string("sideways"), "tab": tab]))
        #expect(badDir.isError)
    }

    // Validates: FR-438
    @Test func aDownloadIsSavedWithItsNameAndTheAnswerNamesThePath() async throws {
        let runner = DownloadSafari()
        let b = SafariBrowser(scripts: runner)
        try await b.pick("10.2")
        let folder = FileManager.default.temporaryDirectory.appending(path: "latchkey-dl-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = try await BrowserCapability.download(ref: "e1", url: nil, browser: b, locked: nil, folder: folder)
        #expect(saved.file.lastPathComponent == "r.txt")
        #expect(try String(contentsOf: saved.file, encoding: .utf8) == "hi")
        #expect(saved.said.contains(saved.file.path) && saved.said.contains("files_read"))
        runner.fetched = #"{"state":"done","status":404,"size":0,"b64":""}"#
        await #expect(throws: SafariBrowser.Failure.self) {
            _ = try await BrowserCapability.download(ref: "e1", url: nil, browser: b, locked: nil, folder: folder)
        }
        runner.fetched = #"{"state":"toobig","size":99000000}"#
        await #expect(throws: SafariBrowser.Failure.self) {
            _ = try await BrowserCapability.download(ref: "e1", url: nil, browser: b, locked: nil, folder: folder)
        }
        // A fetch that took all its time isn't tried again by Latchkey: the deadline would pass.
        runner.fetched = #"{"state":"failed","error":"it took too long"}"#
        await #expect(throws: SafariBrowser.Failure.self) {
            _ = try await BrowserCapability.download(ref: "e1", url: nil, browser: b, locked: nil, folder: folder)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["r.txt"], "nothing more saved")
    }
}
