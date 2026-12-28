import Foundation
import Testing
import WebKit

@testable import Latchkey

/// The problem reports of 2026-12-26: a sign-in's typing that said it emptied a user name it had
/// left, typing that outlasted its call, a page's own file its policy kept from Latchkey, and a
/// report's part that took minutes to fit.
@MainActor @Suite(.serialized) struct RegressionReportsDec26Tests {
    static let base = URL(string: "https://a.test/login")!
    static let login = SavedSignIn(title: "A", site: "a.test", user: "annsmith", password: "pw-a", otp: nil)

    func tool(_ own: OwnPages) throws -> ToolEntry {
        let s = SignInStore(vault: MemoryVault())
        try s.replace(with: [Self.login], at: Date(timeIntervalSince1970: 1_800_000_000))
        return LoginsCapability.fill(store: s, own: own)
    }

    /// The answer said "the field was emptied" while the field still held half the user name.
    // Validates: FR-1377
    @Test func aUserNameWhoseTypingStoppedIsReallyEmptied() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false }, record: { _ in })
        defer { own.closeAll() }
        let moves = """
            <script>
            document.querySelector('[name=email]').addEventListener('input', function (ev) {
              if (ev.target.value.length === 3) document.querySelector('[type=search]').focus();
            });
            </script>
            """
        let p = try await own.open(html: SignInFillTests.onePage() + moves, base: Self.base)
        let r = await (try tool(own)).handler(
            .object(["page": .string(p), "field": .string("e1"), "fill": .string("user")]))
        #expect(r.isError && r.plainText.contains("the field was emptied"), "\(r.plainText)")
        #expect(try await own.page(p).run("document.querySelector('[name=email]').value") == "")
    }

    /// A user name filled in before stays when the password's typing stops.
    // Validates: FR-1377
    @Test func aPasswordWhoseTypingStoppedLeavesTheUserName() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false }, record: { _ in })
        defer { own.closeAll() }
        let moves = """
            <script>
            document.querySelector('[name=pw]').addEventListener('input', function (ev) {
              if (ev.target.value.length === 2) document.querySelector('[type=search]').focus();
            });
            </script>
            """
        let p = try await own.open(html: SignInFillTests.onePage() + moves, base: Self.base)
        let fill = try tool(own)
        let user = await fill.handler(.object(["page": .string(p), "field": .string("e1"), "fill": .string("user")]))
        #expect(!user.isError, "\(user.plainText)")
        let r = await fill.handler(
            .object([
                "page": .string(p), "field": .string("e2"), "fill": .string("password"), "press": .string("e3"),
            ]))
        #expect(r.isError, "\(r.plainText)")
        #expect(try await own.page(p).run("document.querySelector('[name=pw]').value") == "")
        #expect(try await own.page(p).run("document.querySelector('[name=email]').value") == "annsmith")
    }

    /// The same where nothing but Latchkey's own typing marks the field as the user name's
    /// (security review 2026-12-26).
    // Validates: FR-1377
    @Test func aUserNameInAnUnmarkedFieldStaysToo() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false }, record: { _ in })
        defer { own.closeAll() }
        let form = """
            <title>Sign in</title><input data-latchkey="e1" name="login" type="text">
            <input data-latchkey="e2" name="pw" type="password"><button data-latchkey="e3">Sign in</button>
            <input data-latchkey="e5" type="search"><script>
            document.querySelector('[name=pw]').addEventListener('input', function (ev) {
              if (ev.target.value.length === 2) document.querySelector('[type=search]').focus();
            });
            </script>
            """
        let p = try await own.open(html: form, base: Self.base)
        let fill = try tool(own)
        let user = await fill.handler(.object(["page": .string(p), "field": .string("e1"), "fill": .string("user")]))
        #expect(!user.isError, "\(user.plainText)")
        // A field that isn't there: nothing is typed, so nothing is emptied.
        let missing = await fill.handler(
            .object(["page": .string(p), "field": .string("e9"), "fill": .string("user")]))
        #expect(missing.isError)
        #expect(try await own.page(p).run("document.querySelector('[name=login]').value") == "annsmith")
        let r = await fill.handler(
            .object([
                "page": .string(p), "field": .string("e2"), "fill": .string("password"), "press": .string("e3"),
            ]))
        #expect(r.isError, "\(r.plainText)")
        #expect(try await own.page(p).run("document.querySelector('[name=pw]').value") == "")
        #expect(try await own.page(p).run("document.querySelector('[name=login]').value") == "annsmith")
    }

    /// The size comes from the relay: one no part fits in is refused, never a crash (security
    /// review 2026-12-26).
    // Validates: FR-1444
    @Test func aSizeNoPartFitsInIsRefused() async {
        for size in [-1.0, -9.2e18] {
            let r = await ReportPart.answer(
                .object(["since": .number(0), "until": .number(1000), "max_bytes": .number(size)]),
                entries: { _, _ in [] }
            ) { _ in .init(pages: [], notes: []) }
            #expect(r.isError, "\(size)")
        }
    }

    /// The typing had 20 s of its own however late in the call it began, so a call on a slow page
    /// passed the tool's 30 s with no word on what was typed (Constitution II).
    // Validates: FR-1377
    @Test func theTypingsTimeCountsFromTheCallsStart() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false }, record: { _ in })
        defer { own.closeAll() }
        let p = try await own.open(html: SignInFillTests.onePage(), base: Self.base)
        let fill = try tool(own)
        let late = CallSteps(start: .now - .seconds(25))
        let r = await CallSteps.$current.withValue(late) {
            await fill.handler(.object(["page": .string(p), "field": .string("e1"), "fill": .string("user")]))
        }
        #expect(r.isError && r.plainText.contains("ran out"), "\(r.plainText)")
        #expect(!r.plainText.contains("the page changed it"), "nothing was typed: \(r.plainText)")
        #expect(try await own.page(p).run("document.querySelector('[name=email]').value") == "")
    }

    /// github.com's policy lets its scripts fetch no blob: address, so saving a file the page
    /// itself had made failed ("TypeError: Load failed"), though a click saved it.
    // Validates: FR-438
    @Test func savesAFileThePageMadeWhereItsPolicyAllowsNoSuchFetch() async throws {
        let server = try await RoutedServer.start { _ in
            .init(
                headers: [
                    "Content-Type: text/html; charset=utf-8",
                    "Content-Security-Policy: default-src 'none'; script-src 'unsafe-inline'; connect-src 'self'",
                ],
                body: """
                    <title>Made</title><a id="l" download="made.txt">Save made</a><script>
                    document.getElementById('l').href = URL.createObjectURL(new Blob(['made by the page'], { type: 'text/plain' }));
                    </script>
                    """)
        }
        defer { server.stop() }
        let b = LockedBrowser(cookies: { [] }, store: .nonPersistent())
        defer { b.discard() }
        let r = try await b.open("http://127.0.0.1:\(server.port)/")
        let ref = try #require(r.elements.first { $0.label.contains("Save made") }?.ref)
        let got = try await b.fetchFile(ref: ref, url: nil, maxBytes: 1_000_000)
        #expect(got.fetched.state == "done", "\(got.fetched.state) \(got.fetched.error ?? "")")
        #expect(
            Data(base64Encoded: got.fetched.b64 ?? "").map { String(decoding: $0, as: UTF8.self) } == "made by the page"
        )
        #expect(got.suggested == "made.txt")
    }

    /// The Mac sent its part of two reports nearly 3 minutes after the relay asked (it waits 10 s):
    /// a chat of 400 calls with pictures was encoded whole again for each call left out.
    // Validates: FR-1444
    @Test func aPartOfALongChatFitsInSeconds() async throws {
        let picture = String(repeating: "QUJD/0RF", count: 25_000)  // 200 kB
        let calls = (0..<400).map { i in
            Activity(
                at: Date(timeIntervalSince1970: 1_800_000_000 + Double(i)), tool: "files_read", arguments: "{}",
                result: #"[{"type":"image","data":"\#(picture)","mimeType":"image/jpeg","n":\#(i)}]"#, isError: false,
                durationMS: 5, callID: "call_\(i)")
        }
        let args = JSONValue.object([
            "since": .number(1_799_999_999_000), "until": .number(1_800_000_500_000),
            "call_ids": .array((0..<400).map { .string("call_\($0)") }), "max_bytes": .number(1_000_000),
        ])
        let start = ContinuousClock.now
        let r = await ReportPart.answer(args, entries: { _, _ in calls }) { _ in .init(pages: [], notes: []) }
        let took = ContinuousClock.now - start
        #expect(took < .seconds(5), "took \(took)")
        #expect(!r.isError && r.plainText.utf8.count <= 1_000_000)
        let part = try JSONDecoder().decode(ReportPart.Part.self, from: Data(r.plainText.utf8))
        #expect(part.calls.count == 400, "each call is still listed")
        #expect(part.calls.last?.result != nil && part.calls.first?.result == nil, "the oldest copies go first")
        #expect(part.calls.filter { $0.result != nil }.count >= 3, "as many as fit are kept")
        #expect(part.notes.contains { $0.contains("left out") })
    }
}
