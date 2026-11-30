import Foundation
import Network
import Testing
import WebKit

@testable import Latchkey

/// Issue #19 (a problem report of 2026-11-29, 0.8.259, Mac locked): in Latchkey's own browser a
/// school portal signed in with logins_fill showed its dashboard, and loading the dashboard again
/// 18 s later landed on its sign-in form, while Safari stays signed in. The site keeps its bearer
/// token in its Redux state, which redux-persist saves to `localStorage` under `persist:<app>`
/// (falling back to a store that keeps nothing when its test write throws), and signs in through a
/// separate host of the same site, whose session cookie goes with every request to it.
///
/// Here that site runs on this Mac: the app and its sign-in host are two servers on 127.0.0.1 at
/// two ports, so two origins of one site, as the report's two hosts were (names under
/// `.localhost` would be closer, but App Transport Security refuses them over plain HTTP, and a
/// test can't make a certificate WebKit trusts). With redux-persist's own storage test and write,
/// a sign-in that goes to the sign-in host and back, and a dashboard that needs both the stored
/// token and the sign-in host's cookie. The page is loaded again in the same page, as Claude did.
/// Spec 005 FR-421a (one store, in memory, for all of Claude's pages), spec 014 FR-1447.
/// Real WebKit views; no site on the network is reached.
@MainActor @Suite struct RegressionStoredSignInTests {
    /// The app's page, for every address of the app's host: redux-persist's storage test
    /// (`createWebStorage("local")`), its rehydration and its write after a change of state.
    nonisolated static func app(auth: String) -> String {
        """
        <title>Loading</title><body><p id="v">Loading</p><script>
        var AUTH = '\(auth)';
        function show(t) { document.title = t; document.getElementById('v').textContent = t; }
        // redux-persist's getStorage: a test write; when it throws, a store that keeps nothing.
        var storage = (function () {
          var k = 'redux-persist storage test';
          try { var s = window.localStorage; s.setItem(k, 'test'); s.getItem(k); s.removeItem(k); return s; }
          catch (e) { window.storageError = String(e);
            return { getItem: function () { return null; }, setItem: function () {}, removeItem: function () {} }; }
        })();
        // Its write: staged, then written on a timer, each key of the state as JSON in JSON.
        function persist(auth) {
          setTimeout(function () {
            storage.setItem('persist:app', JSON.stringify({
              auth: JSON.stringify(auth), _persist: JSON.stringify({ version: -1, rehydrated: true }) }));
          }, 0);
        }
        function me(token) {
          return fetch(AUTH + '/me', { credentials: 'include', headers: { Authorization: 'Bearer ' + token } })
            .then(function (r) { show(r.ok ? 'Dashboard' : 'Signed out: the sign-in host answered ' + r.status); })
            .catch(function (e) { show('Signed out: ' + e); });
        }
        window.signIn = function () {
          location.href = AUTH + '/authorize?redirect=' + encodeURIComponent(location.origin + '/callback');
          return 'ok';
        };
        var saved = storage.getItem('persist:app');
        var token = saved ? JSON.parse(JSON.parse(saved).auth).token : null;
        if (location.pathname === '/callback') {
          var code = new URLSearchParams(location.search).get('code');
          fetch(AUTH + '/token?code=' + code, { credentials: 'include' })
            .then(function (r) { return r.json(); })
            .then(function (j) { persist({ token: j.token }); history.replaceState(null, '', '/dashboard'); return me(j.token); })
            .catch(function (e) { show('Signed out: ' + e); });
        } else if (token) {
          me(token);
        } else {
          show('Sign in (nothing stored)');
        }
        </script></body>
        """
    }

    /// The sign-in host: it signs in at once (the form is spec 013's, tested elsewhere), sets its
    /// session cookie, and answers the app's calls only with that cookie (and the token).
    nonisolated static func authAnswer(_ r: RoutedServer.Request) -> RoutedServer.Response {
        let cors = [
            "Access-Control-Allow-Origin: \(r.headers["origin"] ?? "null")", "Access-Control-Allow-Credentials: true",
            "Access-Control-Allow-Headers: Authorization",
        ]
        let signedIn = r.headers["cookie"]?.contains("session=s-31") == true
        if r.method == "OPTIONS" { return .init(status: "204 No Content", headers: cors) }
        if r.path.hasPrefix("/authorize") {
            let to = URLComponents(string: r.path)?.queryItems?.first { $0.name == "redirect" }?.value ?? "/"
            return .init(
                status: "302 Found",
                headers: ["Location: \(to)?code=c-7", "Set-Cookie: session=s-31; Path=/; HttpOnly; SameSite=Lax"])
        }
        if r.path.hasPrefix("/token") {
            guard signedIn else { return .init(status: "401 Unauthorized", headers: cors) }
            return .init(headers: cors + ["Content-Type: application/json"], body: #"{"token":"t-55"}"#)
        }
        if r.path.hasPrefix("/me") {
            let ok = signedIn && r.headers["authorization"] == "Bearer t-55"
            return .init(status: ok ? "200 OK" : "401 Unauthorized", headers: cors)
        }
        return .init(status: "404 Not Found")
    }

    /// The page's title once it is one of `titles`, or the last seen after 30 s (GitHub's Mac runner
    /// took over 10 s for the sign-in's three loads and four calls, 2026-11-29).
    func title(_ b: LockedBrowser, oneOf titles: [String]) async throws -> String {
        let deadline = ContinuousClock.now + .seconds(30)
        var seen = ""
        while ContinuousClock.now < deadline {
            seen = try await b.run("document.title")
            if titles.contains(where: { seen.hasPrefix($0) }) { return seen }
            try await Task.sleep(for: .milliseconds(100))
        }
        return seen
    }

    // Validates: FR-421a, FR-1447
    @Test func aSiteThatKeepsItsSignInInStorageAndItsSignInHostsCookieStaysSignedInOnALoadAgain() async throws {
        let auth = try await RoutedServer.start { r in Self.authAnswer(r) }
        defer { auth.stop() }
        let authOrigin = "http://127.0.0.1:\(auth.port)"
        let server = try await RoutedServer.start { _ in
            .init(headers: ["Content-Type: text/html; charset=utf-8"], body: Self.app(auth: authOrigin))
        }
        defer { server.stop() }
        let store = WKWebsiteDataStore.nonPersistent()
        let b = LockedBrowser(cookies: { [] }, store: store)
        defer { b.discard() }
        let app = "http://127.0.0.1:\(server.port)/"
        _ = try await b.open(app)
        let ends = ["Sign in", "Dashboard", "Signed out"]
        #expect(try await title(b, oneOf: ends) == "Sign in (nothing stored)")
        #expect(try await b.run("String(window.storageError || 'none')") == "none", "redux-persist's test write")

        _ = try await b.run("signIn()")
        let signedIn = try await title(b, oneOf: ["Dashboard", "Signed out"])
        #expect(signedIn == "Dashboard", "signed in through the sign-in host: \(signedIn); \(auth.seen.map(\.path))")
        // redux-persist writes on a timer after the change; the report found no key at all.
        try await Task.sleep(for: .milliseconds(300))
        let keys = try await b.run("Object.keys(localStorage).join(',')")
        #expect(keys == "persist:app", "the stored state after signing in")

        // Loaded again in the same page, as in the report.
        _ = try await b.open(app + "dashboard")
        let again = try await title(b, oneOf: ends)
        let cookieSent = auth.seen.contains { $0.path == "/me" && $0.cookie }
        #expect(again == "Dashboard", "stored: \(keys); the sign-in host's cookie sent to /me: \(cookieSent)")
        // FR-1447: and a report names both, never a value.
        let described = await b.describe(name: "pk4m9", macLocked: true, displayAsleep: false, step: .seconds(30))
        let text = JSONValue.array([described]).jsonText
        #expect(text.contains("persist:app"), "\(text.prefix(600))")
        #expect(text.contains("session"), "the sign-in host's cookie is named")
        for secret in ["s-31", "t-55"] { #expect(!text.contains(secret), "\(secret) is never in a report") }
    }

    /// The same through Claude's pages as the report had them: the Mac locked, the site one
    /// Latchkey signs in to itself (spec 013: no copy of Safari's cookies, its own cookies kept),
    /// and the dashboard loaded again in the same page and then in a new page of Claude's.
    // Validates: FR-421a
    @Test func throughClaudesPagesLockedOnASiteLatchkeySignsInToItself() async throws {
        let auth = try await RoutedServer.start { r in Self.authAnswer(r) }
        defer { auth.stop() }
        let authOrigin = "http://127.0.0.1:\(auth.port)"
        let server = try await RoutedServer.start { _ in
            .init(headers: ["Content-Type: text/html; charset=utf-8"], body: Self.app(auth: authOrigin))
        }
        defer { server.stop() }
        let signIns = SignInStore(vault: MemoryVault())
        try signIns.replace(
            with: [SavedSignIn(title: "School", site: "127.0.0.1", user: "ann", password: "pw-1", otp: nil)],
            at: Date(timeIntervalSince1970: 1_800_000_000))
        let sessions = OwnSessions(signIns: signIns, vault: MemoryVault())
        sessions.on = { true }
        let own = OwnPages(cookies: { [] }, isLocked: { true }, record: { _ in }, sessions: sessions)
        defer { own.closeAll() }
        #expect(sessions.isOwn("127.0.0.1"), "a site Latchkey signs in to itself")
        let app = "http://127.0.0.1:\(server.port)/"
        let b = try own.make()
        _ = try await b.open(app)
        #expect(try await title(b, oneOf: ["Sign in", "Dashboard", "Signed out"]) == "Sign in (nothing stored)")
        _ = try await b.run("signIn()")
        #expect(try await title(b, oneOf: ["Dashboard", "Signed out"]) == "Dashboard")
        try await Task.sleep(for: .milliseconds(300))
        _ = try await b.open(app + "dashboard")
        #expect(try await title(b, oneOf: ["Sign in", "Dashboard", "Signed out"]) == "Dashboard", "the same page")
        let other = try own.make()
        _ = try await other.open(app + "dashboard")
        #expect(
            try await title(other, oneOf: ["Sign in", "Dashboard", "Signed out"]) == "Dashboard",
            "a new page of Claude's")
    }
}

/// An HTTP server on 127.0.0.1 that answers each request by its method, path and headers, for a
/// site of several origins (one server each). Remembers each request's path and whether it
/// carried a cookie.
final class RoutedServer: @unchecked Sendable {
    struct Request: Sendable {
        var method: String
        var host: String
        var path: String
        /// Lowercased names.
        var headers: [String: String]
    }

    struct Response: Sendable {
        var status = "200 OK"
        var headers: [String] = []
        var body = ""
    }

    struct Seen: Sendable {
        var host: String
        var path: String
        var cookie: Bool
    }

    private let listener: NWListener
    let port: UInt16
    private let lock = NSLock()
    private var requests: [Seen] = []
    var seen: [Seen] { lock.withLock { requests } }

    private init(listener: NWListener, port: UInt16) {
        self.listener = listener
        self.port = port
    }

    static func start(_ answer: @escaping @Sendable (Request) -> Response) async throws -> RoutedServer {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        final class Box: @unchecked Sendable { var server: RoutedServer? }
        let box = Box()
        listener.newConnectionHandler = { @Sendable connection in
            connection.start(queue: .global())
            Self.receive(connection, Data()) { request in
                guard let server = box.server, let request else {
                    connection.cancel()
                    return
                }
                server.lock.withLock {
                    server.requests.append(
                        Seen(host: request.host, path: request.path, cookie: request.headers["cookie"] != nil))
                }
                let r = answer(request)
                let body = Data(r.body.utf8)
                let head =
                    (["HTTP/1.1 \(r.status)", "Content-Length: \(body.count)", "Connection: close"] + r.headers)
                    .joined(separator: "\r\n") + "\r\n\r\n"
                connection.send(
                    content: Data(head.utf8) + body,
                    completion: .contentProcessed { @Sendable _ in connection.cancel() })
            }
        }
        let ready = AsyncStream<UInt16?> { continuation in
            listener.stateUpdateHandler = { @Sendable state in
                switch state {
                case .ready:
                    continuation.yield(listener.port?.rawValue)
                    continuation.finish()
                case .failed, .cancelled:
                    continuation.yield(nil)
                    continuation.finish()
                default: break
                }
            }
        }
        listener.start(queue: .global())
        for await port in ready {
            guard let port else { break }
            let server = RoutedServer(listener: listener, port: port)
            box.server = server
            return server
        }
        listener.cancel()
        throw SafariBrowser.Failure.failed("the test's server didn't start")
    }

    /// Reads one request's head (bodies aren't used here); nil when the connection ends first.
    private static func receive(
        _ connection: NWConnection, _ had: Data, _ done: @escaping @Sendable (Request?) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { @Sendable data, _, end, error in
            let all = had + (data ?? Data())
            guard let split = all.range(of: Data("\r\n\r\n".utf8)) else {
                if end || error != nil { done(nil) } else { receive(connection, all, done) }
                return
            }
            let lines = String(decoding: all[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let first = lines.first?.split(separator: " ") ?? []
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...]
                    .trimmingCharacters(in: .whitespaces)
            }
            let host = headers["host"].map { String($0.split(separator: ":").first ?? "") } ?? ""
            done(
                Request(
                    method: first.first.map(String.init) ?? "", host: host,
                    path: first.count > 1 ? String(first[1]) : "/", headers: headers))
        }
    }

    func stop() { listener.cancel() }
}
