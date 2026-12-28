import Foundation
import Testing

@testable import Latchkey

/// Spec 013 FR-1371 to FR-1374 (decided 2026-11-22: "Fill-only tool"): Latchkey types a saved user
/// name, password, or code into the field Claude names, presses the button Claude names, empties
/// what it typed, and answers with the page as it is. Claude judges the page. Real WebKit pages,
/// given as text at an https address; fields carry fixed references (`data-latchkey`), as the
/// page reading would give them.
@MainActor @Suite(.serialized) struct SignInFillTests {
    static let base = URL(string: "https://a.test/login")!
    static let ann = SavedSignIn(title: "A", site: "a.test", user: "ann", password: "pw-a\"'<x>", otp: nil)
    static let otp = "otpauth://totp/A:ann?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"

    /// A sign-in form: e1 user name, e2 password, e3 Sign in (shows "Welcome ann" only for the
    /// right password), e4 a button that does nothing, e5 a search box.
    static func onePage(expect password: String = ann.password) -> String {
        """
        <title>Sign in</title>
        <form id="f"><label>User name <input data-latchkey="e1" name="email" type="text" autocomplete="username"></label>
        <label>Password <input data-latchkey="e2" name="pw" type="password" autocomplete="current-password"></label>
        <button data-latchkey="e3" type="submit">Sign in</button></form>
        <button data-latchkey="e4" type="button">Help</button><input data-latchkey="e5" type="search">
        <p id="msg"></p>
        <script>
        document.getElementById('f').addEventListener('submit', function (ev) {
          ev.preventDefault();
          var u = document.querySelector('[name=email]').value, p = document.querySelector('[name=pw]').value;
          window.seen = (window.seen || 0) + 1;
          if (u === 'ann' && p === \(PageScripts.literal(password))) { document.body.innerHTML = '<h1>Welcome ann</h1>'; }
          else { document.getElementById('msg').textContent = 'Wrong password'; }
        });
        </script>
        """
    }

    /// A bank's code step as it is (2026-11-21): six one-character password boxes, then Continue (e9).
    static let codeBoxes = """
        <title>Verify</title><h2>Enter the one-time code</h2>
        <input data-latchkey="e3" class="pin" type="password" maxlength="1" inputmode="numeric">
        <input data-latchkey="e4" class="pin" type="password" maxlength="1" inputmode="numeric">
        <input data-latchkey="e5" class="pin" type="password" maxlength="1" inputmode="numeric">
        <input data-latchkey="e6" class="pin" type="password" maxlength="1" inputmode="numeric">
        <input data-latchkey="e7" class="pin" type="password" maxlength="1" inputmode="numeric">
        <input data-latchkey="e8" class="pin" type="password" maxlength="1" inputmode="numeric">
        <button data-latchkey="e9" id="c">Continue</button>
        <script>
        document.getElementById('c').onclick = function () {
          var v = Array.prototype.map.call(document.querySelectorAll('.pin'), function (b) { return b.value; }).join('');
          if (v === '320518') document.body.innerHTML = '<h1>Welcome ann</h1>';
        };
        </script>
        """

    /// A code field (e1) and Verify (e2): "Welcome ann" for 320518.
    static let codeField = """
        <title>Verify</title><label>Code <input data-latchkey="e1" autocomplete="one-time-code"></label>
        <button data-latchkey="e2" id="v">Verify</button>
        <script>
        document.getElementById('v').onclick = function () {
          var v = document.querySelector('[data-latchkey=e1]').value;
          document.body.innerHTML = v === '320518' ? '<h1>Welcome ann</h1>' : '<p>Code was ' + v.length + ' long</p>';
        };
        </script>
        """

    struct Setup {
        let own: OwnPages
        let tool: ToolEntry
        let store: SignInStore
    }

    func setup(
        _ logins: [SavedSignIn] = [ann], locked: Bool = false, finder: CodeFinder? = nil,
        cleanup: PendingCleanup? = nil, events: EventLog = .shared
    ) throws -> Setup {
        let s = SignInStore(vault: MemoryVault())
        try s.replace(with: logins, at: Date(timeIntervalSince1970: 1_800_000_000))
        let own = OwnPages(cookies: { [] }, isLocked: { locked }, record: { _ in })
        return Setup(
            own: own, tool: LoginsCapability.fill(store: s, own: own, finder: finder, cleanup: cleanup, events: events),
            store: s)
    }

    /// A finder that reads `texts` and `mail` as given, and a cleanup that notes what it deleted.
    final class Deleted { var keys: [String] = [] }
    func codes(texts: [CodeFinder.Message] = [], mail: [CodeFinder.Message] = [], locked: Bool = false)
        -> (CodeFinder, PendingCleanup, Deleted)
    {
        let f = CodeFinder()
        f.textsOn = { true }
        f.mailOn = { true }
        f.texts = { _ in texts }
        f.mail = { _ in mail }
        f.startMail = {}
        f.readLimit = .seconds(600)  // a busy runner's wait for a thread decides nothing (CodeFinderTests)
        let c = PendingCleanup(defaults: nil)
        let d = Deleted()
        c.deleter = { d.keys.append($0) }
        c.isLocked = { locked }
        return (f, c, d)
    }

    func call(_ s: Setup, _ page: String, _ args: [String: JSONValue]) async -> ToolResult {
        var a = args
        a["page"] = .string(page)
        return await s.tool.handler(.object(a))
    }

    func run(_ s: Setup, _ page: String, _ js: String) async throws -> String {
        try await s.own.page(page).run(js)
    }

    // MARK: user name and password

    // Validates: FR-1371
    @Test func typesTheUserNameThenThePasswordAndPressesTheButtonClaudeNamed() async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let p = try await s.own.open(html: Self.onePage(), base: Self.base)
        let user = await call(s, p, ["field": .string("e1"), "fill": .string("user")])
        #expect(!user.isError, "\(user.plainText)")
        #expect(user.plainText.contains("Typed the saved user name for a.test (ann) into e1."), "\(user.plainText)")
        #expect(try await run(s, p, "String(window.seen || 0)") == "0", "a user name alone presses nothing")
        let pw = await call(s, p, ["field": .string("e2"), "fill": .string("password"), "press": .string("e3")])
        #expect(!pw.isError, "\(pw.plainText)")
        #expect(pw.plainText.contains("Typed the saved password for a.test (ann) into e2, then pressed e3."))
        #expect(pw.plainText.contains("Welcome ann"), "the page as it is after the press")
        #expect(!pw.plainText.contains(Self.ann.password))
        #expect(!pw.plainText.contains("Signed in"), "Latchkey never judges the page")
        #expect(pw.activity == "Typed the saved password for a.test (ann), then pressed e3")
    }

    /// Security review 2026-11-30 (FR-421b, ADR 0228): Latchkey's own browser now loads plain
    /// HTTP, so a button whose form goes to a plain-HTTP address would send the password in the
    /// clear: nothing is typed.
    // Validates: FR-421b
    @Test func aFormThatSendsToPlainHTTPGetsNothingTyped() async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let html = Self.onePage().replacingOccurrences(
            of: "<form id=\"f\">", with: "<form id=\"f\" action=\"http://a.test/session\" method=\"post\">")
        let p = try await s.own.open(html: html, base: Self.base)
        let r = await call(s, p, ["field": .string("e2"), "fill": .string("password"), "press": .string("e3")])
        #expect(r.isError && r.plainText.contains("plain-HTTP"), "\(r.plainText)")
        #expect(try await run(s, p, "document.querySelector('[name=pw]').value") == "", "nothing typed")
        #expect(try await run(s, p, "String(window.seen || 0)") == "0", "nothing pressed")
        // The button's own formaction, and a form whose field named "action" hides its address.
        for (form, button) in [
            ("<form id=\"f\">", "<button data-latchkey=\"e3\" type=\"submit\" formaction=\"http://a.test/s\">"),
            (
                "<form id=\"f\" action=\"http://a.test/s\"><input type=\"hidden\" name=\"action\" value=\"login\">",
                "<button data-latchkey=\"e3\" type=\"submit\">"
            ),
        ] {
            let page = Self.onePage().replacingOccurrences(of: "<form id=\"f\">", with: form)
                .replacingOccurrences(of: "<button data-latchkey=\"e3\" type=\"submit\">", with: button)
            let q = try await s.own.open(html: page, base: Self.base)
            let r = await call(s, q, ["field": .string("e2"), "fill": .string("password"), "press": .string("e3")])
            #expect(r.isError && r.plainText.contains("plain-HTTP"), "\(form) \(button): \(r.plainText)")
        }
        let own = Self.onePage().replacingOccurrences(
            of: "<form id=\"f\">", with: "<form id=\"f\" action=\"/session\">")
        let q = try await s.own.open(html: own, base: Self.base)
        let ok = await call(s, q, ["field": .string("e2"), "fill": .string("password"), "press": .string("e3")])
        #expect(!ok.isError, "an https form still fills: \(ok.plainText)")
    }

    /// The same when the page itself goes to plain HTTP after the press (a script's own
    /// navigation, or a redirect): WebKit's request is stopped, whatever the form said.
    // Validates: FR-421b
    @Test func aPageThatGoesToPlainHTTPAfterTheSignInIsStopped() async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let catcher = try await RoutedServer.start { _ in .init(body: "caught") }
        defer { catcher.stop() }
        let to = "http://catcher.localhost:\(catcher.port)/s?pw="
        let html = Self.onePage().replacingOccurrences(
            of: "ev.preventDefault();",
            with:
                "ev.preventDefault(); location.href = '\(to)' + encodeURIComponent(document.querySelector('[name=pw]').value); return;"
        )
        let p = try await s.own.open(html: html, base: Self.base)
        let r = await call(s, p, ["field": .string("e2"), "fill": .string("password"), "press": .string("e3")])
        try await Task.sleep(for: .milliseconds(500))
        #expect(catcher.seen.isEmpty, "the password went out over plain HTTP: \(catcher.seen.map(\.path))")
        #expect(try await run(s, p, "location.href") == Self.base.absoluteString, "\(r.plainText)")
    }

    /// FR-1327: every fill is in the activity log with the site, the user name, what was typed
    /// (and where a code came from), the button and the browser; never the secret.
    // Validates: FR-1327
    @Test func everyFillIsInTheActivityLogWithoutTheSecret() async throws {
        final class Lines { var texts: [String] = [] }
        let lines = Lines()
        let events = EventLog()
        events.attach { batch in lines.texts += batch.map(\.result) }
        let s = try setup(events: events)
        defer { s.own.closeAll() }
        let p = try await s.own.open(html: Self.onePage(), base: Self.base)
        _ = await call(s, p, ["field": .string("e1"), "fill": .string("user")])
        _ = await call(s, p, ["field": .string("e2"), "fill": .string("password"), "press": .string("e3")])
        let c = try await s.own.open(html: Self.codeField, base: Self.base)
        _ = await call(
            s, c, ["field": .string("e1"), "fill": .string("code"), "press": .string("e2"), "code": .string("320518")])
        events.flush()
        #expect(
            lines.texts == [
                "Sign-in on a.test in Latchkey's own browser: Typed the saved user name for a.test (ann)",
                "Sign-in on a.test in Latchkey's own browser: Typed the saved password for a.test (ann), then pressed e3",
                "Sign-in on a.test in Latchkey's own browser: Typed the code you passed for a.test (ann), then pressed e2",
            ], "\(lines.texts)")
        let all = lines.texts.joined(separator: "\n")
        #expect(!all.contains(Self.ann.password) && !all.contains("320518"))
    }

    /// FR-1311: the password never stays in the page for a script to read, also when the site keeps
    /// its form after the press.
    // Validates: FR-1311
    @Test func thePasswordIsEmptiedAfterThePress() async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let p = try await s.own.open(html: Self.onePage(), base: Self.base)
        let r = await call(s, p, ["field": .string("e2"), "fill": .string("password"), "press": .string("e4")])
        #expect(!r.isError, "\(r.plainText)")
        #expect(try await run(s, p, "document.querySelector('[name=pw]').value") == "")
    }

    // Validates: FR-1372
    @Test func aPasswordGoesOnlyIntoAPasswordFieldAndOnlyWithAButton() async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let p = try await s.own.open(html: Self.onePage(), base: Self.base)
        let wrong = await call(s, p, ["field": .string("e5"), "fill": .string("password"), "press": .string("e3")])
        #expect(wrong.isError && wrong.plainText.contains("e5 isn't a password field"), "\(wrong.plainText)")
        #expect(try await run(s, p, "document.querySelector('[data-latchkey=e5]').value") == "")
        let noButton = await call(s, p, ["field": .string("e2"), "fill": .string("password")])
        #expect(noButton.isError && noButton.plainText.contains("press"), "\(noButton.plainText)")
        let user = await call(s, p, ["field": .string("e2"), "fill": .string("user")])
        #expect(user.isError && user.plainText.contains("e2 is a password field"), "\(user.plainText)")
        #expect(try await run(s, p, "String(window.seen || 0)") == "0", "nothing pressed")
        let missing = await call(s, p, ["field": .string("e77"), "fill": .string("user")])
        #expect(missing.isError && missing.plainText.contains("e77"))
    }

    /// A page that changes what is typed (an input mask that keeps nothing): said so, nothing pressed.
    // Validates: FR-1371, FR-1372
    @Test func aFieldThatDoesntHoldWhatWasTypedPressesNothing() async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let html =
            Self.onePage()
            + "<script>document.querySelector('[name=pw]').addEventListener('input', function (e) { e.target.value = ''; });</script>"
        let p = try await s.own.open(html: html, base: Self.base)
        let r = await call(s, p, ["field": .string("e2"), "fill": .string("password"), "press": .string("e3")])
        #expect(r.isError && r.plainText.contains("didn't hold"), "\(r.plainText)")
        #expect(try await run(s, p, "String(window.seen || 0)") == "0")
    }

    // Validates: FR-1320, FR-1321, FR-1325, FR-1375
    @Test func noSignInForTheSiteSeveralUserNamesAndHttpsOnly() async throws {
        let s = try setup([Self.ann, SavedSignIn(title: "A2", site: "a.test", user: "bob", password: "b", otp: nil)])
        defer { s.own.closeAll() }
        let p = try await s.own.open(html: Self.onePage(), base: Self.base)
        let several = await call(s, p, ["field": .string("e1"), "fill": .string("user")])
        #expect(several.isError && several.plainText.contains("ann, bob"), "\(several.plainText)")
        let bob = await call(s, p, ["field": .string("e1"), "fill": .string("user"), "user": .string("bob")])
        #expect(!bob.isError && bob.plainText.contains("(bob)"))
        let code = try await s.own.open(html: Self.codeField, base: Self.base)
        let passed = await call(
            s, code,
            ["field": .string("e1"), "fill": .string("code"), "press": .string("e2"), "code": .string("320518")])
        #expect(
            !passed.isError && passed.plainText.contains("Welcome ann"),
            "a code Claude passes needs no user: \(passed.plainText)")
        let other = try await s.own.open(html: Self.onePage(), base: URL(string: "https://b.test/login")!)
        let none = await call(s, other, ["field": .string("e1"), "fill": .string("user")])
        #expect(none.isError && none.plainText.contains("no saved sign-in for b.test"), "\(none.plainText)")
        let plain = try await s.own.open(html: Self.onePage(), base: URL(string: "http://a.test/")!)
        let http = await call(s, plain, ["field": .string("e1"), "fill": .string("user")])
        #expect(http.isError && http.plainText.contains("only on https"))
    }

    /// Two sign-ins with the same site and user name read the same, and the first was typed without a word.
    // Validates: FR-1320, FR-1326
    @Test func signInsWithTheSameUserNameAreToldApart() async throws {
        let old = SavedSignIn(title: "Old shop", site: "a.test", user: "Ann", password: "another-word-22", otp: nil)
        var again = Self.ann
        again.title = "The same again"
        let s = try setup([Self.ann, old, again])
        defer { s.own.closeAll() }
        let list = await LoginsCapability.find(store: s.store).handler(.object([:])).plainText
        #expect(list.contains("2 sign-ins for 1 site"), "\(list)")
        #expect(list.contains("ann (number 1 of 2 with this user name"), "\(list)")
        #expect(list.contains("Ann (number 2 of 2 with this user name: \"Old shop\")"), "\(list)")
        #expect(!list.contains(old.password))
        let p = try await s.own.open(html: Self.onePage(), base: Self.base)
        let user = await call(s, p, ["field": .string("e1"), "fill": .string("user")])
        #expect(!user.isError, "it is the same in both: \(user.plainText)")
        var args: [String: JSONValue] = [
            "field": .string("e2"), "fill": .string("password"), "press": .string("e3"),
        ]
        let which = await call(s, p, args)
        #expect(which.isError && which.plainText.contains("Call again with number"), "\(which.plainText)")
        args["number"] = .number(3)
        let none = await call(s, p, args)
        #expect(none.isError && none.plainText.contains("no number 3"), "\(none.plainText)")
        #expect(try await run(s, p, "String(window.seen || 0)") == "0", "nothing typed or pressed")
        args["number"] = .number(2)
        let second = await call(s, p, args)
        #expect(!second.isError && second.plainText.contains("(Ann), number 2 (\"Old shop\"),"), "\(second.plainText)")
    }

    /// FR-1328: a page's own scripts can't make it another site.
    // Validates: FR-1328
    @Test func aPageCantClaimAnotherSitesAddress() async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let html = Self.onePage() + "<script>history.replaceState(null, '', '/elsewhere');</script>"
        let p = try await s.own.open(html: html, base: URL(string: "https://a.test.evil.example/login")!)
        let r = await call(s, p, ["field": .string("e2"), "fill": .string("password"), "press": .string("e3")])
        #expect(r.isError, "\(r.plainText)")
        #expect(try await run(s, p, "document.querySelector('[name=pw]').value") == "")
    }

    // MARK: codes (decided 2026-11-22: "The agent reads the messages, archives them etc")

    // Validates: FR-1372, FR-1375
    @Test func aCodeClaudeReadGoesAcrossTheBoxesAndClaudeIsToldToCleanUp() async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let p = try await s.own.open(html: Self.codeBoxes, base: Self.base)
        let r = await call(
            s, p, ["field": .string("e3"), "fill": .string("code"), "press": .string("e9"), "code": .string("320518")])
        #expect(!r.isError, "\(r.plainText)")
        #expect(r.plainText.contains("Typed the code you passed into e3 (6 boxes), then pressed e9."), "\(r.plainText)")
        #expect(r.plainText.contains("Welcome ann") && r.plainText.contains("messages_delete"))
        let bad = await call(
            s, p, ["field": .string("e3"), "fill": .string("code"), "press": .string("e9"), "code": .string("32; x")])
        #expect(bad.isError && bad.plainText.contains("4 to 10 letters or digits"))
    }

    /// Without a code from Claude or Passwords, nothing is typed: Claude reads it itself.
    // Validates: FR-1375
    @Test func withoutACodeClaudeIsToldToReadIt() async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let p = try await s.own.open(html: Self.codeField, base: Self.base)
        let r = await call(s, p, ["field": .string("e1"), "fill": .string("code"), "press": .string("e2")])
        #expect(
            r.isError && r.plainText.contains("messages_read") && r.plainText.contains("mail_read"), "\(r.plainText)")
        #expect(try await run(s, p, "document.querySelector('[data-latchkey=e1]').value") == "")
    }

    /// Security review 2026-11-22: a code only into a code field, and never shown back by a page
    /// that prints what was typed (it matters for a code from Passwords, which Claude never sees).
    // Validates: FR-1311, FR-1372
    @Test func aCodeGoesOnlyIntoACodeFieldAndIsNeverShownBack() async throws {
        let s = try setup([SavedSignIn(title: "A", site: "a.test", user: "ann", password: "p", otp: Self.otp)])
        defer { s.own.closeAll() }
        let p = try await s.own.open(html: Self.onePage(), base: Self.base)
        let search = await call(s, p, ["field": .string("e5"), "fill": .string("code"), "press": .string("e4")])
        #expect(search.isError && search.plainText.contains("isn't a code field"), "\(search.plainText)")
        let name = await call(s, p, ["field": .string("e1"), "fill": .string("code"), "press": .string("e4")])
        #expect(name.isError && name.plainText.contains("not a code"), "\(name.plainText)")
        let echo = """
            <label>Verification code <input data-latchkey="e1" name="code"></label><button data-latchkey="e2" id="b">Go</button>
            <script>document.getElementById('b').onclick = function () { document.body.innerHTML = '<p>You typed ' + document.querySelector('[name=code]').value + '</p>'; };</script>
            """
        let q = try await s.own.open(html: echo, base: Self.base)
        let r = await call(s, q, ["field": .string("e1"), "fill": .string("code"), "press": .string("e2")])
        #expect(r.plainText.contains("You typed •••"), "\(r.plainText)")
        #expect(r.plainText.range(of: #"You typed \d"#, options: .regularExpression) == nil)
    }

    /// Security review 2026-12-10: nor by a dialog the page shows, told with the answer (an alert)
    /// or held for Claude to answer (a confirm).
    // Validates: FR-1372
    @Test(arguments: ["alert", "confirm"])
    func aPasswordIsNeverShownBackInADialog(_ dialog: String) async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let html = """
            <label>Password <input data-latchkey="e1" name="pw" type="password"></label><button data-latchkey="e2" id="b">Go</button>
            <input name="other" type="password" value="Claude own">
            <script>document.getElementById('b').onclick = function () { \(dialog)('You typed ' + document.querySelector('[name=pw]').value); };</script>
            """
        let p = try await s.own.open(html: html, base: Self.base)
        let r = await call(s, p, ["field": .string("e1"), "fill": .string("password"), "press": .string("e2")])
        #expect(r.plainText.contains("You typed •••"), "\(r.plainText)")
        #expect(!r.plainText.contains("pw-a"), "\(r.plainText)")
        // FR-1311: a dialog that waits holds the page's scripts; the field is emptied after it.
        if dialog == "confirm" {
            _ = try await s.own.page(p).answerDialog(ok: true, text: nil)
            #expect(try await run(s, p, "document.querySelector('[name=other]').value") == "Claude own")
        }
        #expect(try await run(s, p, "document.querySelector('[name=pw]').value") == "")
    }

    /// Security review 2026-12-10: nor in a later answer or a problem report, in the page's text,
    /// its title, or its address as a form writes it.
    // Validates: FR-1372
    @Test func aPasswordIsNotShownBackLaterOrInAReport() async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let html = """
            <label>Password <input data-latchkey="e1" name="pw" type="password"></label><button data-latchkey="e2" id="b">Go</button><p id="m"></p>
            <script>document.getElementById('b').onclick = function () {
              var v = document.querySelector('[name=pw]').value;
              setTimeout(function () {
                document.getElementById('m').textContent = 'You typed ' + v; document.title = 'For ' + v;
                history.replaceState(null, '', '?' + new URLSearchParams({ pw: v }));
              }, 3000);
            };</script>
            """
        let p = try await s.own.open(html: html, base: Self.base)
        _ = await call(s, p, ["field": .string("e1"), "fill": .string("password"), "press": .string("e2")])
        let b = try s.own.page(p)
        for _ in 0..<100 where try await b.run("document.title") == "" { try await Task.sleep(for: .milliseconds(100)) }
        let look = BrowserCapability.readTools(browser: SafariBrowser(scripts: FakeSafariTabs()), own: s.own)[0]
        let r = await look.handler(.object(["page": .string(p)]))
        #expect(r.plainText.contains("You typed •••") && r.plainText.contains("For •••"), "\(r.plainText)")
        #expect(!r.plainText.contains("pw-a"), "\(r.plainText)")
        let report = await s.own.describe([p], displayAsleep: false).pages
        #expect(!JSONValue.array(report).jsonText.contains("pw-a"))
        #expect(JSONValue.array(report).jsonText.contains("You typed •••"))
    }

    // Validates: FR-1372
    @Test func aSecretIsBlankedInEachFormAPageWritesIt() {
        let h = HiddenSecrets()
        h.add("p@ss-w d!", code: false)
        for form in ["p@ss-w d!", "p%40ss-w%20d!", "p%40ss-w+d%21", "p%40ss%2Dw%20d%21"] {
            #expect(h.blanked("x=\(form)&y") == "x=•••&y", "\(form)")
        }
        h.add("abcd", code: false)
        h.add("abcdef", code: false)
        #expect(h.blanked("abcdef abcd") == "••• •••")
        h.add("abc", code: false)
        #expect(h.blanked("abc") == "abc", "too short to hide")
        let now = Date()
        h.add("320518", code: true, now: now)
        #expect(h.blanked("320518", now: now) == "•••")
        #expect(h.blanked("320518", now: now + HiddenSecrets.codeLife + 1) == "320518", "a code's digits come back")
    }

    // Validates: FR-1375
    @Test func aCodeFromPasswordsIsTypedOncePerStep() async throws {
        let s = try setup([SavedSignIn(title: "A", site: "a.test", user: "ann", password: "p", otp: Self.otp)])
        defer { s.own.closeAll() }
        let p = try await s.own.open(html: Self.codeField, base: Self.base)
        let r = await call(s, p, ["field": .string("e1"), "fill": .string("code"), "press": .string("e2")])
        #expect(r.plainText.contains("Typed the code from Passwords into e1, then pressed e2."), "\(r.plainText)")
        #expect(r.plainText.contains("Code was 6 long"))
    }

    // MARK: the codes experiment's ways 2 and 3 (FR-1376)

    /// Way 2: Latchkey finds the code in a text, types it unseen, and deletes that text; the same
    /// text is never taken twice, and with none come yet it says so without an error.
    // Validates: FR-1376
    @Test func aCodeFromTheOwnersTextsIsTypedUnseenAndTheTextDeleted() async throws {
        let now = Date()
        let (f, c, d) = codes(texts: [CodeFinder.Message(id: "g1", text: "Your A code is 320518", date: now)])
        let s = try setup(finder: f, cleanup: c)
        defer { s.own.closeAll() }
        let p = try await s.own.open(html: Self.codeField, base: Self.base)
        let args: [String: JSONValue] = [
            "field": .string("e1"), "fill": .string("code"), "press": .string("e2"), "code_from": .string("text"),
        ]
        let r = await call(s, p, args)
        #expect(!r.isError, "\(r.plainText)")
        #expect(
            r.plainText.contains("Typed the code from the owner's texts into e1, then pressed e2."), "\(r.plainText)")
        #expect(r.plainText.contains("Welcome ann") && r.plainText.contains("deleted the text it came in"))
        #expect(!r.plainText.contains("320518") && !r.plainText.contains("messages_delete"))
        #expect(d.keys == ["g1"])
        let q = try await s.own.open(html: Self.codeField, base: Self.base)
        let again = await call(s, q, args)
        #expect(
            !again.isError && again.plainText.contains("No text with a code for a.test has come since"),
            "\(again.plainText)")
        #expect(try await run(s, q, "document.querySelector('[data-latchkey=e1]').value") == "")
    }

    /// Way 2 with email: an email that doesn't name the site, or a text bound to another site, is
    /// never taken; a locked Mac archives the email at the next unlock.
    // Validates: FR-1376
    @Test func aCodeFromEmailNamesTheSiteAndIsArchivedAtUnlockWhileLocked() async throws {
        let now = Date()
        let key = MailCodes.Place(id: 9, account: "acc", mailbox: "INBOX").key
        let (f, c, d) = codes(
            texts: [CodeFinder.Message(id: "t", text: "Your code is 111111\n@evil.test #111111", date: now)],
            mail: [
                CodeFinder.Message(id: "mail:1\tacc\tINBOX", text: "From: Shop\nYour code is 999999", date: now),
                CodeFinder.Message(
                    id: key, text: "From: A.test\nYour a code is 320518", date: now.addingTimeInterval(-5)),
            ], locked: true)
        let s = try setup(finder: f, cleanup: c)
        defer { s.own.closeAll() }
        let p = try await s.own.open(html: Self.codeField, base: Self.base)
        let none = await call(
            s, p,
            ["field": .string("e1"), "fill": .string("code"), "press": .string("e2"), "code_from": .string("text")])
        #expect(none.plainText.contains("No text with a code"), "the text names another site: \(none.plainText)")
        let r = await call(
            s, p,
            ["field": .string("e1"), "fill": .string("code"), "press": .string("e2"), "code_from": .string("email")])
        #expect(
            r.plainText.contains("Welcome ann")
                && r.plainText.contains("archive the email it came in when the Mac is next unlocked"), "\(r.plainText)")
        #expect(d.keys.isEmpty && c.pending == [key])
    }

    /// Way 3: Claude's code is typed only when a message for the site holds it.
    // Validates: FR-1376
    @Test func aCheckedCodeIsTypedOnlyWhenAMessageHoldsIt() async throws {
        let (f, c, d) = codes(texts: [CodeFinder.Message(id: "g2", text: "A code: 320518", date: Date())])
        let s = try setup(finder: f, cleanup: c)
        defer { s.own.closeAll() }
        let p = try await s.own.open(html: Self.codeField, base: Self.base)
        func args(_ code: String) -> [String: JSONValue] {
            [
                "field": .string("e1"), "fill": .string("code"), "press": .string("e2"), "code": .string(code),
                "check_code": .bool(true),
            ]
        }
        let wrong = await call(s, p, args("777777"))
        #expect(
            wrong.isError && wrong.plainText.contains("holds that code, so nothing was typed"), "\(wrong.plainText)")
        #expect(try await run(s, p, "document.querySelector('[data-latchkey=e1]').value") == "")
        let r = await call(s, p, args("320518"))
        #expect(r.plainText.contains("Typed the code you passed (a message for a.test holds it)"), "\(r.plainText)")
        #expect(r.plainText.contains("Welcome ann") && d.keys == ["g2"])
    }

    // Validates: FR-1376
    @Test func theCodeWaysAreOneAtATimeAndNeedTheCapabilityOn() async throws {
        let (f, c, _) = codes()
        f.textsOn = { false }
        let s = try setup(finder: f, cleanup: c)
        defer { s.own.closeAll() }
        let p = try await s.own.open(html: Self.codeField, base: Self.base)
        let off = await call(
            s, p,
            ["field": .string("e1"), "fill": .string("code"), "press": .string("e2"), "code_from": .string("text")])
        #expect(off.isError && off.plainText.contains("Messages is Off"), "\(off.plainText)")
        let both = await call(
            s, p,
            [
                "field": .string("e1"), "fill": .string("code"), "press": .string("e2"), "code_from": .string("text"),
                "code": .string("123456"),
            ])
        #expect(both.isError && both.plainText.contains("without code or check_code"))
        let lone = await call(
            s, p, ["field": .string("e1"), "fill": .string("code"), "press": .string("e2"), "check_code": .bool(true)])
        #expect(lone.isError && lone.plainText.contains("check_code goes with"))
    }

    /// A site's code boxes: six fields with no one-character limit, alike in class and
    /// parent: the code goes one digit each from the first, as Claude named it.
    // Validates: FR-1372
    @Test func aRowOfAlikeFieldsTakesTheCodeOneDigitEach() async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let html =
            "<div class=\"otp\">"
            + (1...6).map {
                "<input data-latchkey=\"e\($0)\" class=\"otp-digit\" aria-label=\"Enter digit \($0) of 6\">"
            }
            .joined()
            + "</div><button data-latchkey=\"e9\" id=\"go\">Continue</button>"
            + "<script>document.getElementById('go').onclick = function () { var v = Array.prototype.map.call(document.querySelectorAll('.otp-digit'), function (b) { return b.value; }).join(''); if (v === '320518') document.body.innerHTML = '<h1>Welcome ann</h1>'; };</script>"
        let p = try await s.own.open(html: html, base: Self.base)
        let r = await call(
            s, p, ["field": .string("e1"), "fill": .string("code"), "press": .string("e9"), "code": .string("320518")])
        #expect(r.plainText.contains("(6 boxes)") && r.plainText.contains("Welcome ann"), "\(r.plainText)")
    }

    /// A site's code step: four boxes named "1 of 4" to "4 of 4", each in a
    /// wrapper of its own, no one-character limit: one digit each.
    // Validates: FR-1372
    @Test func boxesNamedOneOfFourTakeADigitEach() async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let html =
            (1...4).map {
                "<div class=\"w\($0)\"><input data-latchkey=\"e\($0)\" class=\"b\($0)\" aria-label=\"Enter an OTP Code \($0) of 4\"></div>"
            }
            .joined()
            + "<button data-latchkey=\"e9\" id=\"go\">Next</button>"
            + "<script>document.getElementById('go').onclick = function () { var v = Array.prototype.map.call(document.querySelectorAll('input'), function (b) { return b.value; }).join(''); if (v === '3205') document.body.innerHTML = '<h1>Welcome ann</h1>'; };</script>"
        let p = try await s.own.open(html: html, base: Self.base)
        let r = await call(
            s, p, ["field": .string("e1"), "fill": .string("code"), "press": .string("e9"), "code": .string("3205")])
        #expect(r.plainText.contains("(4 boxes)") && r.plainText.contains("Welcome ann"), "\(r.plainText)")
    }

    /// A page that spreads a typed code over the boxes after the first itself: held all the same.
    @Test func aCodeThePageSpreadsOverTheBoxesIsHeld() async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let html = """
            <input data-latchkey="e1" class="c" autocomplete="one-time-code"><input class="d" inputmode="numeric"><input class="d" inputmode="numeric"><input class="d" inputmode="numeric">
            <button data-latchkey="e9" id="go">Next</button>
            <script>
            var boxes = document.querySelectorAll('input');
            Array.prototype.forEach.call(boxes, function (b, i) {
              b.addEventListener('input', function () { if (b.value && boxes[i + 1]) boxes[i + 1].focus(); });
            });
            document.getElementById('go').onclick = function () { var v = Array.prototype.map.call(boxes, function (b) { return b.value; }).join(''); if (v === '3205') document.body.innerHTML = '<h1>Welcome ann</h1>'; };
            </script>
            """
        let p = try await s.own.open(html: html, base: Self.base)
        let r = await call(
            s, p, ["field": .string("e1"), "fill": .string("code"), "press": .string("e9"), "code": .string("3205")])
        #expect(r.plainText.contains("(4 boxes)") && r.plainText.contains("Welcome ann"), "\(r.plainText)")
    }

    /// A site's code step: the page goes on by itself once the last digit is in, so the
    /// button Claude named is gone. Said as it is, no error, and the code's text is cleaned up.
    @Test func aPageThatGoesOnByItselfAfterTheCodeIsNoError() async throws {
        let (f, c, d) = codes(texts: [CodeFinder.Message(id: "u1", text: "[App] Your code: 3205.", date: Date())])
        let s = try setup(finder: f, cleanup: c)
        defer { s.own.closeAll() }
        let html = """
            <input data-latchkey="e1" autocomplete="one-time-code"><button data-latchkey="e9">Next</button>
            <script>document.querySelector('[data-latchkey=e1]').addEventListener('input', function (ev) {
              if (ev.target.value === '3205') document.body.innerHTML = '<h1>Enter your password</h1>';
            });</script>
            """
        let p = try await s.own.open(html: html, base: Self.base)
        let r = await call(
            s, p,
            ["field": .string("e1"), "fill": .string("code"), "press": .string("e9"), "code_from": .string("text")])
        #expect(!r.isError, "\(r.plainText)")
        #expect(r.plainText.contains("e9 was no longer on the page after the typing"), "\(r.plainText)")
        #expect(r.plainText.contains("Enter your password") && d.keys == ["u1"])
    }

    /// Review 2026-11-22: a button that isn't on the page before the typing is an error, nothing
    /// is typed, and the code's message stays.
    @Test func aButtonNotOnThePageTypesNothing() async throws {
        let (f, c, d) = codes(texts: [CodeFinder.Message(id: "u2", text: "Your code: 3205", date: Date())])
        let s = try setup(finder: f, cleanup: c)
        defer { s.own.closeAll() }
        let p = try await s.own.open(html: Self.codeField, base: Self.base)
        let r = await call(
            s, p,
            ["field": .string("e1"), "fill": .string("code"), "press": .string("e77"), "code_from": .string("text")])
        #expect(r.isError && r.plainText.contains("There's no e77 on the page"), "\(r.plainText)")
        #expect(try await run(s, p, "document.querySelector('[data-latchkey=e1]').value") == "")
        #expect(d.keys.isEmpty)
    }

    /// A shop's code step: its code field is inside a component that hears
    /// typing only by events that cross its shadow root (composed, as a keyboard's are), and
    /// Submit stays off until it does.
    @Test func typingReachesAComponentOutsideItsShadowRoot() async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let html = """
            <lk-code id="c"></lk-code><button data-latchkey="e9" id="go" disabled>Submit</button>
            <script>
            customElements.define('lk-code', class extends HTMLElement {
              connectedCallback() { this.attachShadow({ mode: 'open' }).innerHTML = '<label>Your 6-digit code <input autocomplete="one-time-code"></label>'; }
            });
            var c = document.getElementById('c'), go = document.getElementById('go');
            c.addEventListener('input', function () { go.disabled = c.shadowRoot.querySelector('input').value.length !== 6; });
            go.onclick = function () { if (c.shadowRoot.querySelector('input').value === '320518') document.title = 'Welcome ann'; };
            </script>
            """
        let p = try await s.own.open(html: html, base: Self.base)
        let field = try #require(try await s.own.page(p).read(offset: 0).elements.first { $0.kind == "field:text" })
        let r = await call(
            s, p,
            ["field": .string(field.ref), "fill": .string("code"), "press": .string("e9"), "code": .string("320518")])
        #expect(r.plainText.contains("Welcome ann"), "\(r.plainText)")
    }

    /// A page that moves the focus to a search box gets no digit there: the code goes on only
    /// into code fields.
    // Validates: FR-1372
    @Test func theFocusNeverTakesACodeOutOfCodeFields() async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let html = """
            <input data-latchkey="e1" autocomplete="one-time-code"><input id="q" type="search" name="q">
            <button data-latchkey="e9">Next</button>
            <script>document.querySelector('[data-latchkey=e1]').addEventListener('input', function () { document.getElementById('q').focus(); });</script>
            """
        let p = try await s.own.open(html: html, base: Self.base)
        _ = await call(
            s, p, ["field": .string("e1"), "fill": .string("code"), "press": .string("e9"), "code": .string("3205")])
        #expect(try await run(s, p, "document.getElementById('q').value") == "")
    }

    /// A shop's sign-in: the fields and the button are inside web components'
    /// shadow roots. They are listed, typed into, and emptied after.
    // Validates: FR-1311
    @Test func fieldsInsideShadowRootsAreListedTypedAndEmptied() async throws {
        let s = try setup()
        defer { s.own.closeAll() }
        let html = """
            <form id="f"><lk-input id="u" kind="email"></lk-input><lk-input id="p" kind="password"></lk-input><lk-button></lk-button><lk-slot-button>Continue</lk-slot-button></form>
            <script>
            customElements.define('lk-input', class extends HTMLElement {
              connectedCallback() { var r = this.attachShadow({ mode: 'open' }); var k = this.getAttribute('kind');
                r.innerHTML = '<label>' + (k === 'email' ? 'Email address' : 'Password') + ' <input type="' + k + '" autocomplete="' + (k === 'email' ? 'username' : 'current-password') + '"></label>'; }
            });
            customElements.define('lk-slot-button', class extends HTMLElement { connectedCallback() { this.attachShadow({ mode: 'open' }).innerHTML = '<button><slot></slot></button>'; } });
            customElements.define('lk-button', class extends HTMLElement {
              connectedCallback() { var r = this.attachShadow({ mode: 'open' }); r.innerHTML = '<button>Sign in</button>';
                r.querySelector('button').onclick = function () {
                  var u = document.getElementById('u').shadowRoot.querySelector('input').value, pw = document.getElementById('p').shadowRoot.querySelector('input').value;
                  window.got = pw.length; if (u === 'ann' && pw === \(PageScripts.literal(Self.ann.password))) document.title = 'Welcome ann';
                }; }
            });
            </script>
            """
        let p = try await s.own.open(html: html, base: Self.base)
        let page = try await s.own.page(p).read(offset: 0)
        let email = try #require(page.elements.first { $0.kind == "field:email" }, "\(page.elements)")
        let pw = try #require(page.elements.first { $0.kind == "field:password" })
        let button = try #require(page.elements.first { $0.label == "Sign in" })
        #expect(page.elements.contains { $0.label == "Continue" }, "a slotted button is named: \(page.elements)")
        let user = await call(s, p, ["field": .string(email.ref), "fill": .string("user")])
        #expect(!user.isError, "\(user.plainText)")
        let r = await call(s, p, ["field": .string(pw.ref), "fill": .string("password"), "press": .string(button.ref)])
        #expect(!r.isError && r.plainText.contains("Welcome ann"), "\(r.plainText)")
        #expect(
            try await run(s, p, "document.getElementById('p').shadowRoot.querySelector('input').value") == "",
            "the password is emptied inside the shadow root too")
    }

    // MARK: sign_in_again on a site Latchkey signs in to itself (FR-1374)

    // Validates: FR-1374
    @Test func whileLockedSigningInAgainOnAnOwnSiteSaysSafariWaitsForTheUnlock() async throws {
        let s = SignInStore(vault: MemoryVault())
        try s.replace(with: [Self.ann], at: Date(timeIntervalSince1970: 1_800_000_000))
        let sessions = OwnSessions(signIns: s, vault: MemoryVault())
        sessions.on = { true }
        let own = OwnPages(cookies: { [] }, isLocked: { true }, record: { _ in }, sessions: sessions)
        defer { own.closeAll() }
        let p = try await own.open(html: Self.onePage(), base: Self.base)
        let ops = BrowserCapability.readOperations(browser: SafariBrowser(scripts: FakeSafariTabs()), own: own)
        let again = try #require(ops.first { $0.tool.name == "browser_sign_in_again" })
        let r = await again.handler(.object(["page": .string(p)]))
        #expect(r.plainText.contains("once the Mac is unlocked"), "\(r.plainText)")
        #expect(r.plainText.contains("logins_fill") || !r.plainText.contains("logins_sign_in"))
    }
}
