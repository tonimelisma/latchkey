import Foundation
import Testing
import WebKit

@testable import Latchkey

/// Spec 014 FR-1443 to FR-1447, FR-1454: this Mac's part of a problem report, and the page record
/// of Latchkey's own browser (memory only, from a world the page can't see).
@MainActor @Suite struct ReportPartTests {
    let base = URL(string: "https://test.example/")!

    /// Waits up to 10 s for the record to hold an event of each kind.
    private func waitFor(_ kinds: Set<String>, in b: LockedBrowser) async throws -> [PageRecord.Event] {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            let seen = Set(b.record.events.map(\.kind))
            if kinds.isSubset(of: seen) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        return b.record.events
    }

    /// FR-1446: errors and failed promises are recorded, the page sees no trace of the recorder,
    /// and the record is gone once the page closes.
    // Validates: FR-1446, SC-1406
    @Test func thePageIsRecordedFromAWorldItCantSee() async throws {
        let b = LockedBrowser()
        _ = try await b.open(
            html: """
                <p>Shop</p>
                <script>
                  setTimeout(() => { throw new Error('checkout script broke') }, 10);
                  Promise.reject(new Error('fulfilment call refused'));
                </script>
                """, base: base)
        let events = try await waitFor(["error", "load"], in: b)
        // Its failed promise: `PageRequestTests.aFailedPromiseIsRecordedAndThePageCantTell`.
        #expect(
            events.contains { $0.kind == "error" && ($0.text ?? "").contains("checkout script broke") }, "\(events)")
        #expect(events.contains { $0.kind == "load" })
        // The page's own world has no handler.
        #expect(
            try await b.run("String(!!(window.webkit && window.webkit.messageHandlers.latchkeyRecord))") == "false")
        b.discard()
        #expect(b.record.events.isEmpty, "gone with the page")
        // SC-1406: and none of it was ever on disk: not in Latchkey's own folder, its caches, or
        // WebKit's data for it.
        let library = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library")
        let id = Bundle.main.bundleIdentifier ?? "none"
        for folder in [
            AppIdentity.current.supportDirectory, library.appending(path: "Caches/\(id)"),
            library.appending(path: "WebKit/\(id)"),
        ] {
            let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
            while let url = walk?.nextObject() as? URL {
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 20 << 20,
                    let data = try? Data(contentsOf: url)
                else { continue }
                #expect(data.range(of: Data("checkout script broke".utf8)) == nil, "\(url.path)")
            }
        }
    }

    /// FR-1447: the page as it is; every field's value blanked, hidden fields too; cookie names
    /// only; whether it draws.
    // Validates: FR-1447, FR-1448
    @Test func thePageIsDescribedWithItsFieldsBlanked() async throws {
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(
            html: """
                <form><input type="hidden" name="csrf" value="tok-12345-secret">
                <input id="u" value="preset-value-9"><textarea id="t">draft text 77</textarea>
                <button type="submit">Check out</button></form>
                <meta name="csrf-token" content="meta-tok-66"><div contenteditable="true">note 31</div>
                <script>window.__STATE = {token: 'inline-tok-55'}</script>
                """, base: base)
        _ = try await b.run("document.getElementById('u').value = 'typed-4242'; 1")
        let described = await b.describe(name: "pk4m2", macLocked: true, displayAsleep: false, step: .seconds(30))
        guard case .object(let page) = described else {
            Issue.record("not an object")
            return
        }
        let text = JSONValue.object(page).jsonText
        #expect(page["name"] == .string("pk4m2"))
        #expect(page["where"] == .string("own"))
        #expect(page["address"] == .string("https://test.example/"))
        #expect(text.contains("Check out"), "the page's own words stay")
        for secret in [
            "tok-12345-secret", "preset-value-9", "typed-4242", "draft text 77", "meta-tok-66", "note 31",
            "inline-tok-55",
        ] {
            #expect(!text.contains(secret), "\(secret) is blanked")
        }
        guard case .object(let drawing)? = page["drawing"] else {
            Issue.record("no drawing state: \(text.prefix(500))")
            return
        }
        #expect(drawing["mac_locked"] == .bool(true))
        #expect(drawing["visibility"] != nil)
        // A problem report (2026-12-03): a page whose next view waits on an animation may stay
        // put in a hidden tab; the report counts the page's animations by state.
        if case .object? = drawing["animations"] {} else { Issue.record("animations: \(drawing)") }
        #expect(page["record"] != nil)
        #expect(page["cookies"] != nil)
    }

    /// FR-1447 (a site's problem report of 2026-11-29: a site that keeps its sign-in in its storage and in
    /// a cookie of its sign-in host came back signed out, and the report showed neither): the
    /// site's cookies, its other hosts' too, each with its domain, and the page's stored keys with
    /// their sizes; never a value.
    // Validates: FR-1447
    @Test func thePagesStorageAndItsSitesCookiesAreNamedWithoutValues() async throws {
        let data = WKWebsiteDataStore.nonPersistent()
        let b = LockedBrowser(store: data)
        defer { b.discard() }
        _ = try await b.open(html: "<p>Dashboard</p>", base: URL(string: "https://app.shop.example/")!)
        _ = try await b.run(
            "localStorage.setItem('persist:app', 'stored-token-31' + 'x'.repeat(985)); sessionStorage.setItem('tab', 'tab-value-8'); 1"
        )
        let store = data.httpCookieStore
        for (domain, name, value) in [
            ("auth.shop.example", "session_security", "cookie-value-77"), (".shop.example", "seen", "cookie-value-78"),
            ("other.example", "elsewhere", "cookie-value-79"),
        ] {
            let c = try #require(
                HTTPCookie(properties: [.domain: domain, .path: "/", .name: name, .value: value, .secure: "TRUE"]))
            await store.setCookie(c)
        }
        let described = await b.describe(name: "pk4m3", macLocked: false, displayAsleep: false, step: .seconds(30))
        guard case .object(let page) = described else {
            Issue.record("not an object")
            return
        }
        let text = JSONValue.object(page).jsonText
        for secret in ["stored-token-31", "tab-value-8", "cookie-value-77", "cookie-value-78", "cookie-value-79"] {
            #expect(!text.contains(secret), "\(secret) is never in a report")
        }
        #expect(
            page["cookies"]
                == .array([
                    .object(["name": .string("seen"), "domain": .string(".shop.example")]),
                    .object(["name": .string("session_security"), "domain": .string("auth.shop.example")]),
                ]), "\(page["cookies"].map { JSONValue.array([$0]).jsonText } ?? "none")")
        #expect(
            page["storage"]
                == .object([
                    "local": .array([.object(["key": .string("persist:app"), "size": .number(1000)])]),
                    "session": .array([.object(["key": .string("tab"), "size": .number(11)])]),
                ]), "\(page["storage"].map { JSONValue.array([$0]).jsonText } ?? "none")")
    }

    /// Security review 2026-12-02: in a Safari tab the snapshot runs in the page's world, where a
    /// page can make getAnimations answer any keys; a report keeps only the four states with
    /// counts. And a Safari tab's requests each say when they started.
    // Validates: FR-1447
    @Test func animationsAreKeptOnlyAsCountsAndRequestsSayWhenTheyStarted() async throws {
        let counts = JSONValue.object(["running": .number(2), "finished": .number(1)])
        #expect(PageRecord.animations(counts) == counts)
        #expect(
            PageRecord.animations(.object([String(repeating: "x", count: 5000): .number(1)])) == .string("unreadable"))
        #expect(PageRecord.animations(.object(["running": .string("2")])) == .string("unreadable"))
        #expect(PageRecord.animations(.string("unreadable")) == .string("unreadable"))
        #expect(PageRecord.animations(nil) == nil)
        // A Safari tab's requests keep only their known fields, each string cut.
        let given = JSONValue.array([
            .object([
                "address": .string("https://a.example/x?token=1"), "type": .string(String(repeating: "t", count: 5000)),
                "status": .number(200), "time": .string("2026-01-05T10:00:00.000Z"), "extra": .string("y"),
            ])
        ])
        guard case .array(let kept)? = PageRecord.safariRecord(given), case .object(let one)? = kept.first else {
            Issue.record("no record")
            return
        }
        #expect(one["extra"] == nil)
        #expect(one["type"] == .string(String(repeating: "t", count: 40)))
        #expect(one["address"] == .string("https://a.example/x?token=%E2%80%A6"), "\(one)")
        #expect(one["time"] == .string("2026-01-05T10:00:00.000Z"))
        #expect(one["kind"] == .string("request"))
        let html = "<!DOCTYPE html><title>T</title><img src=\"/pixel.png\"><p>x</p>"
        let server = try await OneFileServer.start(type: "text/html; charset=utf-8", body: Data(html.utf8))
        defer { server.stop() }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open("http://127.0.0.1:\(server.port)/")
        let snap = try await b.run(PageRecord.safariSnapshot)
        guard case .object(let page) = try JSONDecoder().decode(JSONValue.self, from: Data(snap.utf8)),
            case .array(let requests)? = page["requests"], case .object(let first)? = requests.first,
            case .string(let time)? = first["time"]
        else {
            Issue.record("no request with a time: \(snap.prefix(600))")
            return
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        #expect(iso.date(from: time) != nil, "\(time)")
    }

    /// Security review 2026-11-29: storage a page may not use (an opaque origin throws on reading
    /// it) and a key cut inside an emoji each lost the whole snapshot (source, drawing, title).
    // Validates: FR-1447
    @Test func unreadableStorageOrAnOddKeyKeepsTheRestOfThePage() async throws {
        let sandboxed = LockedBrowser()
        defer { sandboxed.discard() }
        _ = try await sandboxed.open(html: "<p>Opaque page</p>", base: URL(string: "about:blank")!)
        guard
            case .object(let a) = await sandboxed.describe(
                name: "pk4m4", macLocked: false, displayAsleep: false, step: .seconds(30))
        else {
            Issue.record("not an object")
            return
        }
        #expect(a["source"] != nil, "\(JSONValue.object(a).jsonText.prefix(400))")
        if case .object(let s)? = a["storage"] {
            #expect(s["local"] == .string("unreadable (SecurityError)"), "\(JSONValue.object(s).jsonText)")
        } else {
            Issue.record("no storage: \(JSONValue.object(a).jsonText.prefix(400))")
        }
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(html: "<p>Emoji keys</p>", base: URL(string: "https://emoji.example/")!)
        _ = try await b.run("localStorage.setItem('k'.repeat(99) + '\\u{1F600}', 'v'); 1")
        guard
            case .object(let e) = await b.describe(
                name: "pk4m5", macLocked: false, displayAsleep: false, step: .seconds(30))
        else {
            Issue.record("not an object")
            return
        }
        #expect(e["source"] != nil, "\(JSONValue.object(e).jsonText.prefix(400))")
        #expect(
            e["storage"]
                == .object([
                    "local": .array([
                        .object(["key": .string(String(repeating: "k", count: 99) + "\u{1F600}"), "size": .number(1)])
                    ]),
                    "session": .array([]),
                ]), "\(e["storage"].map { JSONValue.array([$0]).jsonText } ?? "none")")
    }

    /// FR-1446 (a site's problem report of 2026-11-29: signed out with the Mac locked, and
    /// nothing said whether WebKit had ended the page's process): a page whose web process ended
    /// says so in its record and in Latchkey's log.
    // Validates: FR-1446
    @Test func aPageWhoseWebProcessEndedSaysSo() async throws {
        let b = LockedBrowser()
        defer { b.discard() }
        b.name = "pk4m6"
        _ = try await b.open(html: "<p>Dashboard</p>", base: base)
        _ = try await b.run("setTimeout(function () { confirm('Leave?') }, 50); 1")
        let deadline = ContinuousClock.now + .seconds(5)
        while b.held == nil, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(b.held != nil)
        let loads = b.record.events.filter { $0.kind == "load" }.count
        b.webViewWebContentProcessDidTerminate(WKWebView())
        #expect(b.record.events.contains { $0.kind == "ended" }, "\(b.record.events.map(\.kind))")
        // Security review 2026-11-29: the dialog went with the process; the page isn't left
        // refusing scripts for it.
        #expect(b.held == nil)
        // As WebKit does when nobody handles this: the page loads again (handling it turns that off).
        let until = ContinuousClock.now + .seconds(5)
        while b.record.events.filter({ $0.kind == "load" }).count == loads, ContinuousClock.now < until {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(b.record.events.filter { $0.kind == "load" }.count > loads, "\(b.record.events.map(\.kind))")
        #expect(
            EventLog.shared.shown(category: "browser", limit: 50).contains {
                $0.result.contains("pk4m6") && $0.result.contains("web process ended")
            })
    }

    /// Request addresses keep their query's names, never its values.
    // Validates: FR-1446
    @Test func addressesLoseTheirQueryValues() {
        let shown = PageRecord.shownAddress("https://shop.example/api/checkout?token=abc123&cart=9#x")
        #expect(shown.hasPrefix("https://shop.example/api/checkout?token="), "\(shown)")
        #expect(shown.contains("cart=") && !shown.contains("abc123") && !shown.contains("#x"), "\(shown)")
        #expect(!PageRecord.shownAddress("https://user:pw@shop.example/a?x=1").contains("pw"))
        #expect(!PageRecord.shownAddress("not an address ?token=abc123").contains("abc123"))
    }

    /// Security review 2026-11-25: what Claude types into a password or code field is known, so the
    /// relay can blank it; the page's made-up events aren't recorded.
    // Validates: FR-1448
    @Test func secretFieldsAreKnownAndMadeUpEventsIgnored() async throws {
        let b = LockedBrowser()
        defer { b.discard() }
        _ = try await b.open(
            html: """
                <input type="password" data-latchkey="e1"><input autocomplete="one-time-code" data-latchkey="e2">
                <input type="search" data-latchkey="e3">
                """, base: base)
        #expect(try await b.run(PageRecord.secretField("e1")) == "yes")
        #expect(try await b.run(PageRecord.secretField("e2")) == "yes")
        #expect(try await b.run(PageRecord.secretField("e3")) == "no")
        #expect(try await b.run(PageRecord.secretField("e9\"]")) == "missing", "a reference is passed as data")
        _ = try await b.type("e1", text: "pw-secret-77", submit: false)
        _ = try await b.type("e3", text: "plain search", submit: false)
        #expect(b.record.secrets == ["pw-secret-77"], "only what went into the password field")
        _ = try await b.run(
            "for (let i = 0; i < 5; i++) dispatchEvent(new ErrorEvent('error', {message: 'made up ' + i})); 1")
        try await Task.sleep(for: .milliseconds(300))
        #expect(!b.record.events.contains { ($0.text ?? "").contains("made up") })
    }

    /// security review 2026-11-27 (FR-1448): what Claude typed into a password field stays known
    /// for blanking after the page is gone (closed, or a Safari tab Latchkey lost and forgot), so a
    /// report from the chat that typed it still blanks it in the calls.
    // Validates: FR-1448
    @MainActor @Test func aClosedPagesTypedPasswordIsStillBlanked() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let name = try await own.open(
            html: #"<input type="password" data-latchkey="e1">"#, base: URL(string: "https://test.example/")!)
        _ = try await own.page(name).type("e1", text: "pw-gone-4242", submit: false)
        #expect(await own.typedSecrets([name]) == ["pw-gone-4242"])
        own.close(name)
        #expect(await own.typedSecrets([name]) == ["pw-gone-4242"], "kept for blanking after the close")
        #expect(own.listing() == "No page is open in Latchkey's own browser.")
    }

    /// 2026-11-29: Claude closes its pages before it files a report, so every report said "0 pages"
    /// and a site signing out on reload couldn't be looked into. A closed page's record and the
    /// page as it was when it closed (fields blanked as for an open page) stay in memory for
    /// `keptFor`, and a part asked for after the close still carries them.
    // Validates: FR-1446, FR-1447
    @MainActor @Test func aClosedPagesRecordIsStillInTheReport() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let name = try await own.open(
            html: """
                <input id="u" value="kept-field-31"><p>Signed out</p>
                <script>setTimeout(() => { throw new Error('session check failed') }, 10)</script>
                """, base: base)
        _ = try await waitFor(["error"], in: own.page(name))
        #expect(own.close(name))
        let args = JSONValue.object([
            "since": .number(0), "until": .number(Date().timeIntervalSince1970 * 1000),
            "pages": .array([.string(name)]),
        ])
        let result = await ReportPart.answer(args, entries: nil) { names in
            let found = await own.describe(names, displayAsleep: false)
            return ReportPart.Described(pages: found.pages, notes: found.notes)
        }
        guard case .array(let items) = result.content, case .string(let text)? = items.first?["text"] else {
            Issue.record("no text")
            return
        }
        let part = try JSONDecoder().decode(ReportPart.Part.self, from: Data(text.utf8))
        #expect(part.pages.count == 1, "\(part.notes)")
        #expect(!part.notes.contains { $0.contains("isn't open any more") }, "\(part.notes)")
        let page = try #require(part.pages.first)
        #expect(page["name"] == .string(name))
        #expect(page["closed"] != nil, "says when it closed")
        #expect(page.jsonText.contains("session check failed"), "the record: \(page.jsonText.prefix(600))")
        #expect(page.jsonText.contains("Signed out"), "the page as it was when it closed")
        #expect(!page.jsonText.contains("kept-field-31"), "its fields blanked as for an open page")
        #expect(own.listing() == "No page is open in Latchkey's own browser.", "closed for Claude")
    }

    /// The kept copy is memory only and forgotten `keptFor` after the close; pausing or turning the
    /// browser off (closeAll) forgets it at once.
    // Validates: FR-1446
    @MainActor @Test func aClosedPageIsForgottenAfterItsTime() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false }, keptFor: 0.5)
        defer { own.closeAll() }
        let name = try await own.open(html: "<p>a</p>", base: base)
        own.close(name)
        #expect(await own.describe([name], displayAsleep: false).pages.count == 1)
        try await Task.sleep(for: .seconds(1))
        let later = await own.describe([name], displayAsleep: false)
        #expect(later.pages.isEmpty && later.notes == ["page \(name) isn't open any more"], "\(later)")

        let other = try await own.open(html: "<p>b</p>", base: base)
        let view = try own.page(other)
        own.close(other)
        own.closeAll()
        #expect(await own.describe([other], displayAsleep: false).pages.isEmpty, "closeAll forgets it")
        #expect(
            await view.describe(name: other, macLocked: false, displayAsleep: false)["note"] != nil,
            "closeAll discards a page still being described (security review 2026-11-29)")
    }

    /// Security review 2026-11-29: at most `keptLimit` closed pages are being described (their
    /// views alive) at once; a page closed beyond that is discarded at once and not kept.
    // Validates: FR-1446
    @MainActor @Test func atMostTenClosingPagesLiveAtOnce() async throws {
        let own = OwnPages(cookies: { [] }, limit: OwnPages.keptLimit + 2, isLocked: { false })
        defer { own.closeAll() }
        var names: [String] = []
        for i in 0...OwnPages.keptLimit { names.append(try await own.open(html: "<p>\(i)</p>", base: base)) }
        let last = try own.page(names.last!)
        for n in names { own.close(n) }
        #expect(
            await last.describe(name: "x", macLocked: false, displayAsleep: false)["note"] != nil,
            "the page closed beyond the limit has no view any more")
        let kept = await own.describe(Array(names.dropLast()), displayAsleep: false)
        #expect(kept.pages.count == OwnPages.keptLimit && kept.notes.isEmpty, "\(kept.notes)")
        let beyond = await own.describe([names.last!], displayAsleep: false)
        #expect(beyond.pages.isEmpty && beyond.notes == ["page \(names.last!) isn't open any more"], "\(beyond)")
    }

    /// A part's log can be nearly all one site's cookie changes.
    /// Trimmed for size, such lines go before errors and connection, power and permission lines.
    // Validates: FR-1444
    @Test func errorsAndConnectionLinesOutlastBrowserLines() throws {
        var part = ReportPart.Part()
        for i in 0..<200 {
            part.log.append(.init(time: "t\(i)", category: "browser", text: String(repeating: "x", count: 200)))
        }
        part.log.insert(.init(time: "t0", category: "connection", text: "Connected to the relay"), at: 0)
        part.log.insert(.init(time: "t1", category: "power", text: "The Mac woke"), at: 1)
        part.log.insert(.init(time: "t2", category: "permissions", text: "Automation of Safari: allowed"), at: 2)
        part.log.insert(.init(time: "t3", category: "browser", error: true, text: "A page crashed"), at: 3)
        let text = try #require(ReportPart.fit(part, maxBytes: 4000))
        for kept in ["Connected to the relay", "The Mac woke", "Automation of Safari", "A page crashed"] {
            #expect(text.contains(kept), "\(kept) fits")
        }
    }

    /// The record keeps the newest events only.
    // Validates: FR-1446
    @Test func theRecordIsBounded() {
        let r = PageRecord()
        for i in 0..<(PageRecord.limit + 20) { r.add(PageRecord.Event(time: "t", kind: "request", text: "\(i)")) }
        #expect(r.events.count == PageRecord.limit)
        #expect(r.events.last?.text == "\(PageRecord.limit + 19)")
        #expect(r.dropped == 20)
        for i in 0..<60 { r.typedSecret("secret-\(i)") }
        #expect(r.secrets.count == 50 && r.secrets.last == "secret-59", "the newest are kept")
    }

    /// FR-1444: the part holds the span's public log lines (never a private one), this Mac's copy
    /// of the chat's calls (never another chat's), and the pages; it fits the size asked.
    // Validates: FR-1444
    @Test func thePartHoldsTheLogTheCallsAndThePages() async throws {
        let now = Date()
        let entries: ReportPart.Entries = { _, _ in
            [
                Activity.event(.connection, "Connected to the relay"),
                Activity.event(.connection, "Connected to relay.example.net", systemLog: false),
                Activity(
                    at: now, tool: "browser_act", arguments: "{}", result: #"[{"type":"text","text":"clicked e5"}]"#,
                    isError: false, durationMS: 120, callID: "call_A"),
                Activity(
                    at: now, tool: "files_read", arguments: "{}", result: #"[{"type":"text","text":"another chat"}]"#,
                    isError: false, durationMS: 3, callID: "call_B"),
            ]
        }
        let args = JSONValue.object([
            "report": .string("fb_X"), "since": .number(0), "until": .number(now.timeIntervalSince1970 * 1000 + 1000),
            "call_ids": .array([.string("call_A")]), "pages": .array([.string("pk4m2"), .string("gone1")]),
            "max_bytes": .number(100_000),
        ])
        let result = await ReportPart.answer(args, entries: entries, readLimit: .seconds(60)) { names in
            ReportPart.Described(
                pages: [.object(["name": .string(names[0]), "source": .string("<html>cart</html>")])],
                notes: ["page gone1 isn't open any more"])
        }
        #expect(!result.isError)
        guard case .array(let items) = result.content, case .string(let text)? = items.first?["text"] else {
            Issue.record("no text")
            return
        }
        let part = try JSONDecoder().decode(ReportPart.Part.self, from: Data(text.utf8))
        #expect(part.log.map(\.text) == ["Connected to the relay"], "only the public line: \(text.prefix(800))")
        #expect(part.calls.map(\.callID) == ["call_A"])
        #expect(text.contains("clicked e5") && !text.contains("another chat") && !text.contains("relay.example.net"))
        #expect(part.pages.count == 1 && part.notes.contains("page gone1 isn't open any more"))
        #expect(!part.privateNames.isEmpty, "the host and login names, for the relay to replace")

        let limit = text.utf8.count - 20  // something must go: the call's copy first
        let small = ReportPart.fit(part, maxBytes: limit)
        #expect(small != nil && small!.utf8.count <= limit && !(small ?? "").contains("clicked e5"))
        #expect((small ?? "").contains("left out"))
    }

    /// Security review 2026-11-25: the Mac gives a part only while it shares reports itself.
    // Validates: FR-1443
    @Test func noPartUnlessThisMacShares() {
        #expect(ReportPart.refusal(sharing: true, blocked: false, paused: false) == nil)
        #expect(ReportPart.refusal(sharing: false, blocked: false, paused: false)?.isError == true)
        #expect(ReportPart.refusal(sharing: true, blocked: true, paused: false)?.isError == true)
        #expect(ReportPart.refusal(sharing: true, blocked: false, paused: true)?.isError == true)
    }

    /// FR-1443: announced in hello, so only a relay that knows the request asks; the relay's name
    /// for the tool (agentproto.ReportPartTool).
    // Validates: FR-1443
    @Test func theFeatureIsAnnounced() {
        #expect(Hello.supportedFeatures.contains("report_part"))
        #expect(ReportPart.tool == "latchkey_report_part")
    }

    /// Spec 014 FR-1400: one setting, Off for a new install.
    // Validates: FR-1400
    @Test func sharingIsOneSettingOffForANewInstall() throws {
        let name = "report-sharing-\(UUID().uuidString)"
        let d = try #require(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        #expect(!AppModel.sharesReports(d), "a new install")
        d.set(true, forKey: "shareProblemReports")
        #expect(AppModel.sharesReports(d))
        #expect(SharingText.title == "Share Problem Reports with Latchkey's Developer")
    }

    /// FR-1402: what the Owner reads before sharing takes effect: what a report holds, that Claude
    /// writes it and leaves secrets out, that only the developer can read it, and that it can be
    /// turned off at any time.
    // Validates: FR-1402
    @Test func turningSharingOnSaysWhatItMeans() {
        let t = SharingText.explanation
        for words in [
            "Latchkey sends its developer a report by itself", "Nobody asks you or your AI first",
            "what your AI wrote about the problem", "what you asked and what it answered",
            "Passwords, codes, and cookie values that your AI used with Latchkey are left out", "can remain",
            "only the developer can read them",
            "You can turn this off at any time",
        ] {
            #expect(t.contains(words), "\(words)")
        }
    }

    /// FR-1454: the setting says plainly what a report holds and what is left out.
    // Validates: FR-1454
    @Test func theSettingSaysWhatAReportHolds() {
        let t = SharingText.explanation
        let said = [
            "tool calls", "logs", "web pages", "screenshot", "Passwords, codes, and cookie values", "turn this off",
        ]
        for words in said {
            #expect(t.contains(words), "\(words)")
        }
    }
}
