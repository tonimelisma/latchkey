import AppKit
import Foundation
import Testing
import WebKit

@testable import Latchkey

/// Problem reports of December 2026 about Latchkey's own browser: a page's timers on a locked Mac
/// (issue #19), scripts that end in a Promise, new windows, scripts from a file; and what Claude is
/// told of a Safari tab that isn't drawn. Real WebKit views; no site on the network is reached.
@MainActor @Suite struct RegressionBrowserDTests {
    let base = URL(string: "https://timers.example/")!

    /// Issue #19: a site's app (redux-persist) writes its sign-in to storage one of some
    /// 230 parts per timer tick. With the Mac locked and its display asleep, WebKit counts the
    /// page "visually idle" (it still says it is visible) and runs its timers once a second, so
    /// nothing was stored minutes after the sign-in and loading the page again signed it out. Here
    /// the page's window is ordered out, which makes it idle too.
    // Validates: FR-467a
    @Test func aPagesTimersKeepRunningWhenWebKitCountsItIdle() async throws {
        let b = LockedBrowser(cookies: { [] }, store: .nonPersistent())
        defer { b.discard() }
        let site = URL(string: "https://idle-\(UUID().uuidString.lowercased()).example/")!
        _ = try await b.open(html: "<title>App</title><p>x</p>", base: site)
        let window = try #require(
            NSApp.windows.first { ($0.contentView as? WKWebView)?.url?.host() == site.host() }, "the page's window")
        _ = try await b.run("window.n = 0; setInterval(function () { window.n++ }, 0); 1")
        window.orderOut(nil)
        try await Task.sleep(for: .seconds(1))
        _ = try await b.run("window.n = 0; 1")
        try await Task.sleep(for: .seconds(4))
        let ticks = Int(try await b.run("String(window.n)")) ?? 0
        #expect(ticks > 40, "ticks in 4 s: \(ticks) (4 when WebKit slows an idle page's timers)")
    }

    /// Two reports: a script whose last value is a Promise failed with WebKit's "unsupported type",
    /// after it had run.
    // Validates: FR-463a
    @Test func aScriptThatEndsInAPromiseGivesItsValue() async throws {
        let b = LockedBrowser(cookies: { [] }, store: .nonPersistent())
        defer { b.discard() }
        _ = try await b.open(html: "<title>App</title><p id='p'>x</p>", base: base)
        #expect(
            try await b.run("new Promise(function (r) { setTimeout(function () { r('later') }, 50) })") == "later")
        #expect(
            try await b.run("(function () { return Promise.resolve({ a: 1 }).then(function (v) { return v }) })()")
                == #"{"a":1}"#)
        // Statements before it stay the page's own globals, as in a script without a Promise.
        #expect(
            try await b.run(
                "var kept = 7; let also = 1; window.runs = (window.runs || 0) + 1; Promise.resolve(kept + also)")
                == "8")
        #expect(try await b.run("kept + '/' + also + '/' + window.runs") == "7/1/1", "globals kept, run once")
        // A Promise that isn't the last value isn't waited for.
        #expect(try await b.run("new Promise(function () {}).then(function () {}); 'launched'") == "launched")
        // No trace in the page.
        #expect(
            try await b.run(
                "Object.getOwnPropertyNames(window).filter(function (k) { return /^latchkey/.test(k) }).length + ''")
                == "0")
        await #expect {
            _ = try await b.run("Promise.reject(new Error('no luck')).then(function () {})")
        } throws: { "\($0)".contains("no luck") }
    }

    /// Claude's code runs once and whole, in the page it was meant for, and what it declares stays
    /// (security review 2026-12-10).
    // Validates: FR-463a
    @Test func aScriptThatEndsInAPromiseRunsWholeInItsPage() async throws {
        let b = LockedBrowser(cookies: { [] }, store: .nonPersistent(), mayCopy: { false })
        defer { b.discard() }
        _ = try await b.open(html: "<title>App</title><p id='p'>x</p>", base: base)
        // A dialog before the last value: the rest still runs once Claude answers.
        await #expect {
            _ = try await b.run("window.sure = confirm('Sure?'); Promise.resolve(window.after = 'ran')")
        } throws: { if case SafariBrowser.Failure.dialogHeld = $0 { true } else { false } }
        _ = try await b.answerDialog(ok: true, text: nil)
        #expect(try await b.run("window.sure + '/' + window.after") == "true/ran")
        // Functions are declared, not only looked at.
        _ = try? await b.run("async function helper() { return 5 }")
        #expect(try await b.run("typeof helper") == "function")
        _ = try? await b.run("window.went = go(); function go() { return typeof fetch('about:blank').catch }")
        #expect(try await b.run("window.went") == "function")
        // A function first, an address in the text, a comma: each still awaited.
        #expect(try await b.run("function later() { return Promise.resolve(4) }; later().then(String)") == "4")
        #expect(try await b.run("var u = 'https://x.example/'; Promise.resolve(u.length)") == "18")
        #expect(try await b.run("window.x = 1, Promise.resolve('second')") == "second")
        // Many comments don't hang the check.
        let began = ContinuousClock.now
        _ = PageScripts.promiseLast(String(repeating: "/**/", count: 200) + " var x = 1; fetch(x)")
        #expect(ContinuousClock.now - began < .seconds(1))
        // What is commented out stays so.
        _ = try? await b.run("window.q = /'/g; // don't; Promise.resolve(window.hidden = 1)")
        #expect(try await b.run("String(window.hidden)") == "undefined")
    }

    /// What can't be shown as text says so, and that the script ran.
    // Validates: FR-463a
    @Test func aScriptsValueThatCantBeShownSaysTheScriptRan() async throws {
        let b = LockedBrowser(cookies: { [] }, store: .nonPersistent())
        defer { b.discard() }
        _ = try await b.open(html: "<title>App</title><p id='p'>x</p>", base: base)
        await #expect {
            _ = try await b.run("window.ran = 'yes'; document.getElementById('p')")
        } throws: { "\($0)".contains("The script ran") && "\($0)".contains("await") }
        #expect(try await b.run("window.ran") == "yes")
    }

    /// A page with two kinds of new window, and the window itself, which answers its opener.
    nonisolated static func site(_ r: RoutedServer.Request) -> RoutedServer.Response {
        let html = ["Content-Type: text/html; charset=utf-8"]
        if r.path.hasPrefix("/window") {
            return .init(
                headers: html,
                body: "<title>Window</title><p>New</p><script>if (opener) opener.postMessage('hello', '*')</script>")
        }
        return .init(
            headers: html,
            body:
                "<title>Opener</title><a href='/window?link' target='_blank'>Elsewhere</a><script>addEventListener('message', function (e) { window.got = e.data })</script>"
        )
    }

    func soon(_ what: () async throws -> Bool) async rethrows -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if try await what() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return try await what()
    }

    /// A report: `window.open` in Claude's script loaded the address into Claude's own page, whose
    /// state was lost. It opens another page of Claude's, which knows its opener, and Claude is
    /// told its name; the window closing itself closes that page.
    // Validates: FR-446b
    @Test func aWindowTheScriptOpensIsAnotherPageOfClaudes() async throws {
        let server = try await RoutedServer.start { Self.site($0) }
        defer { server.stop() }
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let b = try own.make()
        let address = "http://127.0.0.1:\(server.port)/"
        _ = try await b.open(address)
        #expect(try await b.run("window.w = window.open('/window', 'loader'); String(!!window.w)") == "true")
        #expect(try await soon { try await b.run("String(window.got)") == "hello" }, "the window reached its opener")
        #expect(try await b.run("document.title") == "Opener", "Claude's page stayed")
        let others = own.names.filter { $0 != b.name }
        #expect(others.count == 1, "\(own.names)")
        let told = b.takeDialogs().joined()
        let name = try #require(others.first)
        #expect(told.contains("\"\(name)\""), "\(told)")
        #expect(try await own.page(name).read(offset: 0).title == "Window")
        _ = try await b.run("window.w.close(); 1")
        #expect(await soon { own.names == [b.name] }, "\(own.names)")
    }

    /// A site can't fill Claude's pages: a page has two windows at most, and a window never takes
    /// another page's place (security review 2026-12-10).
    // Validates: FR-446b
    @Test func aSiteCantFillClaudesPagesWithWindows() async throws {
        let server = try await RoutedServer.start { Self.site($0) }
        defer { server.stop() }
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let b = try own.make()
        _ = try await b.open("http://127.0.0.1:\(server.port)/")
        _ = try await b.run("for (var i = 0; i < 4; i++) window.open('/window?' + i); 1")
        #expect(own.names.count == 3, "\(own.names)")
        #expect(b.takeDialogs().joined().contains("wasn't opened"))
        _ = try await b.run("window.open('/window?more'); 1")
        #expect(own.names.count == 3, "also in a later action: \(own.names)")

        let full = OwnPages(cookies: { [] }, limit: 1, isLocked: { false })
        defer { full.closeAll() }
        let only = try full.make()
        _ = try await only.open("http://127.0.0.1:\(server.port)/")
        #expect(try await only.run("String(window.open('/window'))") == "null")
        #expect(full.names == [only.name])
    }

    /// After a sign-in was typed, no window that can reach the page goes to plain HTTP either: not
    /// a new one, and not one open already (security review 2026-12-10).
    // Validates: FR-421b, FR-446b
    @Test func aWindowDoesntGoToPlainHTTPAfterASignIn() async throws {
        let asked = Asked()
        let server = try await RoutedServer.start { r in
            asked.add(r.path)
            return Self.site(r)
        }
        defer { server.stop() }
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let b = try own.make()
        _ = try await b.open("http://127.0.0.1:\(server.port)/")
        _ = try await b.run("window.w = window.open('/window', 'first'); 1")
        #expect(try await soon { try await b.run("String(window.got)") == "hello" })
        b.refusePlainHTTP(for: .seconds(60))
        _ = try await b.run("window.w.location = '/taken?open'; 1")
        _ = try await b.run("window.open('/taken?new'); 1")
        try await Task.sleep(for: .seconds(1))
        #expect(!asked.all.contains { $0.hasPrefix("/taken") }, "\(asked.all)")
    }

    /// A window's dialog stops the web process it shares with its opener: a script in the opener is
    /// answered with the dialog at once instead of waiting (security review 2026-12-10).
    // Validates: FR-446b
    @Test func aWindowsDialogIsToldInItsOpenerToo() async throws {
        let server = try await RoutedServer.start { r in
            r.path.hasPrefix("/asks")
                ? .init(
                    headers: ["Content-Type: text/html"], body: "<title>Asks</title><script>confirm('Sure?')</script>")
                : Self.site(r)
        }
        defer { server.stop() }
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let b = try own.make()
        _ = try await b.open("http://127.0.0.1:\(server.port)/")
        _ = try? await b.run("window.open('/asks'); 1")
        let name = try #require(own.names.first { $0 != b.name })
        let window = try own.page(name)
        #expect(await soon { window.held != nil })
        let began = ContinuousClock.now
        await #expect {
            _ = try await b.run("document.title")
        } throws: { if case SafariBrowser.Failure.dialogHeld(let page, _, _) = $0 { page == name } else { false } }
        #expect(ContinuousClock.now - began < .seconds(3))
        _ = try await window.answerDialog(ok: true, text: nil)
        #expect(try await b.run("document.title") == "Opener")
    }

    /// The Owner's clipboard is out of reach of an empty window the page fills itself, too.
    // Validates: FR-446b
    @Test func anEmptyWindowCantReachTheClipboard() async throws {
        let server = try await RoutedServer.start { Self.site($0) }
        defer { server.stop() }
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let b = try own.make()
        _ = try await b.open("http://127.0.0.1:\(server.port)/")
        let look = { (w: String) in "String(\(w).Document.prototype.execCommand).length + ''" }
        let refused = try await b.run(look("window"))
        #expect(try await b.run("window.w = window.open(''); String(!!window.w)") == "true")
        #expect(try await b.run(look("window.w")) == refused, "the window's execCommand is Latchkey's")
    }

    /// A link made for a new window still opens in Claude's page, and the answer says so.
    // Validates: FR-446b
    @Test func aLinkForANewWindowOpensInThePageAndSaysSo() async throws {
        let server = try await RoutedServer.start { Self.site($0) }
        defer { server.stop() }
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let b = try own.make()
        let p = try await b.open("http://127.0.0.1:\(server.port)/")
        let link = try #require(p.elements.first { $0.label.contains("Elsewhere") })
        let after = try await b.click(link.ref)
        #expect(after.title == "Window")
        #expect(own.names == [b.name])
        let told = b.takeDialogs().joined()
        #expect(told.contains("this page"), "\(told)")
    }

    /// A report: tens of kilobytes of code had to be pasted into each call.
    // Validates: FR-463b
    @Test func aScriptCanComeFromAFileOnTheMac() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "script-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "a.js")
        try Data("1 + 1".utf8).write(to: file)
        #expect(try BrowserCapability.scriptCode(.object(["code_path": .string(file.path)])) == "1 + 1")
        #expect(try BrowserCapability.scriptCode(.object(["code": .string("2")])) == "2")
        #expect(throws: (any Error).self) {
            try BrowserCapability.scriptCode(.object(["code": .string("2"), "code_path": .string(file.path)]))
        }
        #expect(throws: (any Error).self) { try BrowserCapability.scriptCode(.object([:])) }
        #expect(throws: (any Error).self) {
            try BrowserCapability.scriptCode(.object(["code_path": .string(folder.path)]))
        }
        try Data([0xFF, 0xFE, 0x00]).write(to: file)
        #expect(throws: (any Error).self) {
            try BrowserCapability.scriptCode(.object(["code_path": .string(file.path)]))
        }
    }

    /// A report: a site's sign-in page showed only its footer in a background Safari tab of
    /// Claude's, read four times, and no answer said that Safari doesn't draw such a tab.
    // Validates: FR-465a
    @Test func aReadingOfATabSafariDoesntDrawSaysSo() throws {
        func page(_ hidden: String) throws -> PageScripts.Page {
            try PageScripts.decode(
                #"{"title": "Sign in", "url": "https://login.example/", "total": 1, "text": "©", "elements": [], "hidden": \#(hidden)}"#
            )
        }
        let note = PageScripts.undrawnNote(try page("true"))
        #expect(note.contains("document.hidden") && note.contains("show_in_safari"), "\(note)")
        #expect(PageScripts.undrawnNote(try page("false")).isEmpty)
    }
}

/// The paths a test's server was asked for.
private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    func add(_ path: String) { lock.withLock { paths.append(path) } }
    var all: [String] { lock.withLock { paths } }
}
