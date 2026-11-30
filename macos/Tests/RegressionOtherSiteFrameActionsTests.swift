import Foundation
import Testing

@testable import Latchkey

/// Issue #22: choosing in a list, scrolling, and attaching files on a control of another site's
/// frame in Latchkey's own browser (spec 005 FR-498). The page is at 127.0.0.1 and the frame at
/// localhost, another site to the browser; the frame tells the page each trusted-or-not change
/// it sees, and the page shows it in its title. Real WebKit views; no site on the network.
@MainActor @Suite struct RegressionOtherSiteFrameActionsTests {
    /// A frame of another site with a list, a part that scrolls (with a button in it), and a
    /// file field.
    static let controls = """
        <title>Embed</title>
        <body style="margin:0">
        <select id="size" aria-label="Size"><option>Small</option><option>Medium</option><option>Large</option></select>
        <div id="box" style="height:40px;width:200px;overflow:auto"><div style="height:400px"><button>Inside</button></div></div>
        <input id="doc" type="file" aria-label="Your document">
        <select id="plan" aria-label="Plan"><option>Monthly</option><option>Yearly</option></select>
        <!-- Elements named like Latchkey's world's globals (DOM clobbering): they must name nothing. -->
        <a id="__lkFrame" href="#"></a><a id="__lkFrame" name="refs" href="#"></a>
        <form id="refs"><input name="f1e1" type="hidden"></form>
        <script>
        addEventListener('message', function (ev) {
          if (ev.data === 'dump') top.postMessage('attrs=' + document.querySelectorAll('[data-latchkey],[data-latchkey-fill]').length, '*');
        });
        document.getElementById('plan').addEventListener('change', function () { if (confirm('Switch plan?')) top.postMessage('plan switched', '*'); });
        document.getElementById('size').addEventListener('change', function (ev) { top.postMessage('size=' + ev.target.value, '*'); });
        document.getElementById('box').addEventListener('scroll', function (ev) { top.postMessage('scrolled ' + (ev.target.scrollTop > 0), '*'); });
        document.getElementById('doc').addEventListener('change', function (ev) {
          var f = ev.target.files;
          if (!f.length) return;
          var r = new FileReader();
          r.onload = function () { top.postMessage('files=' + f.length + ' ' + f[0].name + ' ' + r.result, '*'); };
          r.readAsText(f[0]);
        });
        </script>
        </body>
        """

    static func page(port: UInt16, path: String = "/embed") -> String {
        """
        <title>Shop</title>
        <body style="margin:0">
        <iframe src="http://localhost:\(port)\(path)" style="display:block;border:0;width:360px;height:120px"></iframe>
        <script>addEventListener('message', function (ev) { document.title = ev.data; });</script>
        </body>
        """
    }

    func served(_ server: OneFileServer) -> URL { URL(string: "http://127.0.0.1:\(server.port)/")! }

    /// The frame's control labelled `label`, once the frame has loaded, at most 10 s.
    func control(_ b: LockedBrowser, _ label: String) async throws -> PageScripts.Element? {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            let p = try await b.read(offset: 0)
            if let e = p.elements.first(where: { $0.label.hasPrefix(label) && $0.ref.hasPrefix("f") }) { return e }
            try await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }

    /// The page's title once it starts with `wanted`, else the last one seen, at most 5 s.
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

    static func said(_ error: any Error) -> String {
        if case .failed(let m)? = error as? SafariBrowser.Failure { return m }
        return "\(error)"
    }

    // Validates: FR-499b
    @Test func anOptionIsChosenInAListOfAnotherSitesFrame() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.controls.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.page(port: server.port), base: served(server))
        let size = try #require(await control(b, "Size"), "the frame's list isn't listed")
        let r = try await b.choose(size.ref, options: ["Medium"])
        #expect(r.detail.contains("Medium"), "\(r.detail)")
        #expect(try await title(b, startsWith: "size=") == "size=Medium")
        await #expect {
            _ = try await b.choose(size.ref, options: ["Huge"])
        } throws: { error in
            Self.said(error).contains("Small") && Self.said(error).contains("Large")
        }
    }

    // Validates: FR-499b
    @Test func aPartOfAnotherSitesFrameIsScrolled() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.controls.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.page(port: server.port), base: served(server))
        let inside = try #require(await control(b, "Inside"))
        let r = try await b.scroll(inside.ref, direction: "down", amount: 100)
        #expect(r.detail.contains("\"element\":true"), "\(r.detail)")
        #expect(try await title(b, startsWith: "scrolled") == "scrolled true")
    }

    // Validates: FR-499b
    @Test func aFileIsAttachedToAFieldOfAnotherSitesFrame() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.controls.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.page(port: server.port), base: served(server))
        let doc = try #require(await control(b, "Your document"))
        let file = PageScripts.Attachment(name: "note.txt", type: "text/plain", data: Data("hello".utf8))
        _ = try await b.attach(doc.ref, files: [file])
        #expect(try await title(b, startsWith: "files=") == "files=1 note.txt hello")
    }

    /// Saving a file from another site's frame stays refused (FR-498).
    // Validates: FR-498
    @Test func savingFromAnotherSitesFrameIsRefused() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.controls.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.page(port: server.port), base: served(server))
        let inside = try #require(await control(b, "Inside"))
        await #expect {
            _ = try await b.fetchFile(ref: inside.ref, url: nil, maxBytes: 1000)
        } throws: { error in
            Self.said(error).contains("another site's frame")
        }
    }

    /// Security review 2026-11-29: the frame's change handler asks a question: the answer says the
    /// dialog is waiting (as on the page), not that the frame didn't answer.
    // Validates: FR-499b
    @Test func aDialogTheFramesListShowsIsSaid() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.controls.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.page(port: server.port), base: served(server))
        let plan = try #require(await control(b, "Plan"))
        await #expect {
            _ = try await b.choose(plan.ref, options: ["Yearly"])
        } throws: { error in
            if case .dialogHeld(_, _, let message)? = error as? SafariBrowser.Failure {
                return message.contains("Switch plan?")
            }
            return false
        }
    }

    /// Security review 2026-11-29: a reference from the frame's earlier page names nothing once
    /// the frame shows a new one, and nothing of Latchkey's is written into the frame's page.
    // Validates: FR-499b
    @Test func anOldReferenceInANewFramePageNamesNothingAndNothingIsWritten() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.controls.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: Self.page(port: server.port), base: served(server))
        let size = try #require(await control(b, "Size"))
        _ = try await b.choose(size.ref, options: ["Large"])
        #expect(try await title(b, startsWith: "size=") == "size=Large")
        _ = try await b.run("document.querySelector('iframe').src += '?again'; 'ok'")
        try await Task.sleep(for: .milliseconds(500))
        _ = try #require(await control(b, "Size"))
        await #expect(throws: SafariBrowser.Failure.self) { _ = try await b.choose(size.ref, options: ["Small"]) }
        // The frame tells how many of Latchkey's attributes its page carries: none.
        _ = try await b.run("document.querySelector('iframe').contentWindow.postMessage('dump', '*'); 'ok'")
        #expect(try await title(b, startsWith: "attrs=") == "attrs=0")
    }

    /// FR-499a: in a check that the person is human (here a frame at Cloudflare's challenge
    /// path), nothing is chosen, scrolled or attached either.
    // Validates: FR-499a
    @Test func nothingIsDoneInAHumanCheckFrame() async throws {
        let server = try await OneFileServer.start(type: "text/html", body: Data(Self.controls.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(
            html: Self.page(port: server.port, path: "/cdn-cgi/challenge-platform/h/b/turnstile"), base: served(server))
        let size = try #require(await control(b, "Size"))
        await #expect {
            _ = try await b.choose(size.ref, options: ["Medium"])
        } throws: { error in
            Self.said(error).contains("show they are human")
        }
        let inside = try #require(await control(b, "Inside"))
        await #expect(throws: SafariBrowser.Failure.self) {
            _ = try await b.scroll(inside.ref, direction: "down", amount: 100)
        }
        #expect(try await b.read(offset: 0).title == "Shop", "nothing reached the frame")
    }
}
