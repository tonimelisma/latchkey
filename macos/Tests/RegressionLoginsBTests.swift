import Foundation
import Testing

@testable import Latchkey

/// Regression cases of sign-in (docs/regression-coverage.md), batch B. Real WebKit pages
/// given as text at an https address, as in SignInFillTests; the Mac's lock is a stand-in.
@MainActor @Suite struct RegressionLoginsBTests {
    struct Setup {
        let own: OwnPages
        let tool: ToolEntry
    }

    func setup(locked: Bool) throws -> Setup {
        let s = SignInStore(vault: MemoryVault())
        try s.replace(with: [SignInFillTests.ann], at: Date(timeIntervalSince1970: 1_800_000_000))
        let own = OwnPages(cookies: { [] }, isLocked: { locked }, record: { _ in })
        return Setup(own: own, tool: LoginsCapability.fill(store: s, own: own))
    }

    func call(_ s: Setup, _ page: String, _ args: [String: JSONValue]) async -> ToolResult {
        var a = args
        a["page"] = .string(page)
        return await s.tool.handler(.object(a))
    }

    /// regressions.logins_out_of_time (Costco, 0.8.216): the old sign-in ran past the relay's 60 s
    /// and left the password in the page's field. A fill is one action: its own deadline is well
    /// under the relay's, it answers with the page as it is even while the page keeps changing
    /// after the press, and the password is gone from the field.
    @Test func aFillAnswersInTimeOnAPageThatKeepsChangingAndLeavesNoPassword() async throws {
        let deadline = try #require(try setup(locked: false).tool.tool.deadlineMS)
        #expect(deadline <= 30_000 && deadline < 60_000, "\(deadline)")
        let s = try setup(locked: false)
        defer { s.own.closeAll() }
        // After the press the page never settles: it writes a line every 100 ms.
        let html =
            SignInFillTests.onePage(expect: "something else")
                + """
                <div id="busy"></div><script>
                document.getElementById('f').addEventListener('submit', function () {
                  var n = 0, busy = document.getElementById('busy');
                  setInterval(function () { busy.textContent = 'Signing on ' + (++n); }, 100);
                });
                </script>
                """
        let p = try await s.own.open(html: html, base: SignInFillTests.base)
        let started = ContinuousClock.now
        let r = await call(s, p, ["field": .string("e2"), "fill": .string("password"), "press": .string("e3")])
        // Every wait after the press is bounded; GitHub's runner is slower than any Mac (43 s
        // there, 2026-11-24), so the bound here only catches a wait that never ends.
        #expect(ContinuousClock.now - started < .seconds(120), "\(ContinuousClock.now - started)")
        #expect(!r.isError, "\(r.plainText)")
        #expect(r.plainText.contains("then pressed e3"), "\(r.plainText)")
        #expect(try await s.own.page(p).run("document.querySelector('[name=pw]').value") == "")
        #expect(!r.plainText.contains(SignInFillTests.ann.password))
    }

    /// regressions.logins_locked_bank_slow (Bank A while locked, 0.8.218): a page still signing in
    /// after the password was answered "refused the sign-in", counted against the saved password,
    /// and moved to Safari's cookies. Now, while locked, the answer is the page as it is, judged by
    /// nobody, and the page stays where it was.
    @Test func whileLockedASlowSignInIsAnsweredWithThePageAndNotJudged() async throws {
        let s = try setup(locked: true)
        defer { s.own.closeAll() }
        let html = """
            <title>Sign on</title>
            <form id="f"><label>User ID <input data-latchkey="e1" name="u" autocomplete="username"></label>
            <label>Password <input data-latchkey="e2" name="pw" type="password" autocomplete="current-password"></label>
            <button data-latchkey="e3" type="submit">Sign On</button></form><p id="msg"></p>
            <script>
            document.getElementById('f').addEventListener('submit', function (ev) {
              ev.preventDefault(); document.getElementById('msg').textContent = 'Please wait while we sign you on';
            });
            </script>
            """
        let p = try await s.own.open(html: html, base: SignInFillTests.base)
        let user = await call(s, p, ["field": .string("e1"), "fill": .string("user")])
        #expect(!user.isError, "\(user.plainText)")
        let pw = await call(s, p, ["field": .string("e2"), "fill": .string("password"), "press": .string("e3")])
        #expect(!pw.isError, "\(pw.plainText)")
        #expect(pw.plainText.contains("Please wait while we sign you on"), "the page as it is: \(pw.plainText)")
        for said in [user.plainText, pw.plainText] {
            #expect(!said.contains("refused") && !said.contains("Signed in"), "nobody judges the page: \(said)")
        }
        #expect(s.own.safariPage(p) == nil, "still in Latchkey's own browser")
        // Nothing is counted against the saved password: the next fill types it again.
        let again = await call(s, p, ["field": .string("e2"), "fill": .string("password"), "press": .string("e3")])
        #expect(!again.isError, "\(again.plainText)")
    }
}

/// Issue #13 (security review of #12): a logins_fill in a Safari tab of Claude's that the relay
/// cancels after the typing (its deadline, the connection ending) still empties what it typed.
/// Safari's scripts run in `osascript`, which `ProcessCommands.launch` ends at once in a cancelled
/// task, so a clean-up run in the call's own task never reached the page.
@MainActor @Suite struct RegressionLoginsCancelledTests {
    /// Plays `osascript` around FakeSafariTabs: a script started in a cancelled task is ended
    /// before it reaches Safari; the fill script (the one holding the secret) answers that it
    /// typed; the press waits until the call is cancelled.
    final class CancellingSafari: ScriptRunner, @unchecked Sendable {
        let tabs = FakeSafariTabs()
        let secret: String
        private let lock = NSLock()
        private var pressingNow = false
        private var clearedNow = false
        var pressing: Bool { lock.withLock { pressingNow } }
        var cleared: Bool { lock.withLock { clearedNow } }

        init(secret: String) { self.secret = secret }

        func run(_ script: String, _ args: [String]) async throws -> String {
            if Task.isCancelled { throw CancellationError() }
            guard script == SafariBrowser.Script.tabJavaScript, args.count > 5 else {
                return try await tabs.run(script, args)
            }
            var given = args
            given[5] = Self.code(args[5])
            let code = given[5]
            if code.contains("e.click()"), !args[5].hasPrefix(SafariBrowser.fileMark) {
                lock.withLock { pressingNow = true }
                try await Task.sleep(for: .seconds(60))  // ended by the call's cancellation
            }
            var out = try await tabs.run(script, given)
            if code.contains(PageScripts.clearSignIn) { lock.withLock { clearedNow = true } }
            if code.contains(secret) {
                // The fill script's own answer, as Safari gives it after typing.
                var lines = out.split(separator: "\n", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
                let both = try JSONDecoder().decode([String].self, from: Data(lines[3].utf8))
                let typed = [#"ok\#t{"step":"filled"}"#, both[1]]
                lines[3] = String(data: try JSONEncoder().encode(typed), encoding: .utf8)!
                out = lines.joined(separator: "\n")
            }
            return out
        }

        /// The script itself, also when it came in a private script file.
        static func code(_ arg: String) -> String {
            guard arg.hasPrefix(SafariBrowser.fileMark) else { return arg }
            let path = String(arg.dropFirst(SafariBrowser.fileMark.count))
            return (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        }
    }

    // Validates: FR-1378
    @Test func aFillCancelledAfterTheTypingStillEmptiesTheField() async throws {
        let login = SavedSignIn(title: "Shop", site: "shop.example", user: "ann", password: "pw-shop-13", otp: nil)
        let store = SignInStore(vault: MemoryVault())
        try store.replace(with: [login], at: Date(timeIntervalSince1970: 1_800_000_000))
        let safari = CancellingSafari(secret: login.password)
        let own = OwnPages(cookies: { [] }, isLocked: { false }, record: { _ in })
        defer { own.closeAll() }
        let browser = SafariBrowser(scripts: safari, settleLimit: .seconds(3))
        let look = BrowserCapability.readTools(browser: browser, own: own).first { $0.tool.name == "browser_look" }!
        let shown = await look.handler(
            .object(["url": .string("https://www.shop.example/login"), "show_in_safari": .bool(true)]))
        #expect(!shown.isError, "\(shown.content.jsonText)")
        let page = try #require(SignInRoutingTests.pageName(shown.content.jsonText), "\(shown.content.jsonText)")
        let fill = LoginsCapability.fill(store: store, own: own)
        let call = Task {
            await fill.handler(
                .object([
                    "page": .string(page), "field": .string("e2"), "fill": .string("password"),
                    "press": .string("e3"),
                ]))
        }
        let deadline = ContinuousClock.now + .seconds(30)
        while !safari.pressing, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(safari.pressing, "the password was typed and the press began")
        call.cancel()  // the relay gives up on the call
        let r = await call.value
        #expect(r.isError, "\(r.plainText)")
        #expect(safari.cleared, "the field was emptied although the call was cancelled: \(r.plainText)")
        #expect(r.plainText.contains("cancelled"), "said as Latchkey's own stop: \(r.plainText)")
        #expect(!r.plainText.contains(login.password))
    }
}
