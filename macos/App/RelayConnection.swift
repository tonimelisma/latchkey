import Foundation

enum ConnectionStatus: Equatable, Sendable {
    case notPaired
    case connecting
    case connected
    case waiting(until: Date)  // reconnecting after a failure
    case signInAgain  // 4001
    case revoked  // 4002: this Mac was disconnected from the account
    case replaced  // 4003
    case updateRequired  // 4004
    /// 4001 "account suspended": still paired; retried every 5 minutes (FR-204).
    case suspended

    /// The status before the connection has reported anything: a Mac with a stored pairing is
    /// paired from the first moment, so a fully set up Mac starts with no window (FR-205).
    static func atStart(paired: Bool) -> ConnectionStatus { paired ? .connecting : .notPaired }

    /// Whether this Mac belongs to an account. Only "not paired" and "revoked" send the Owner
    /// back to the Connect step of setup.
    var isPaired: Bool { self != .notPaired && self != .revoked }
}

/// What the connection needs from the rest of the app.
struct ConnectionHooks: Sendable {
    var state: @Sendable () async -> AgentState
    var tools: @Sendable () async -> [Tool]
    /// Runs a call. It calls `received` once the activity log is sure to show the call, which tells
    /// the relay that this Mac has it (FR-022d).
    var call: @Sendable (Call, _ received: @escaping @Sendable () -> Void) async -> ToolResult
    var status: @Sendable (ConnectionStatus) async -> Void
    var notice: @Sendable (Notice) async -> Void
    /// The Claude apps with access, each time the relay sends the list (FR-192).
    var clients: @Sendable ([ClientEntry]) async -> Void = { _ in }
    /// Each time a connection is established (after `welcome`); not awaited by the connection.
    var connected: @Sendable () async -> Void = {}
    /// The name to ask for in hello (spec 010 FR-1002); nil keeps the relay's.
    var name: @Sendable () async -> String? = { nil }
    /// The name the relay kept, from each welcome.
    var welcomed: @Sendable (String?) async -> Void = { _ in }
    /// Whether the relay's operator blocks forwarding problem reports, from each welcome (spec 014
    /// FR-1415a).
    var reportsBlocked: @Sendable (Bool) async -> Void = { _ in }
    /// The sign-ins this Mac holds, asked for only when a Linux server with a browser is online (FR-1720); nil
    /// when it never held any or can't read them now.
    var logins: @Sendable () async -> LoginsUpdate? = { nil }
}

/// The one outbound WebSocket to the relay (agent-protocol.md). Reconnects by itself
/// with backoff; `reconnectNow` skips the wait (network change, wake).
actor RelayConnection {
    private let identity: DeviceIdentity
    nonisolated var relayURL: URL { identity.relayURL }
    private let hooks: ConnectionHooks
    private let policy = ReconnectPolicy()
    private let session: URLSession

    private var loop: Task<Void, Never>?
    /// The connection once the relay has welcomed this Mac; nothing else is sent before then
    /// (a state update sent during the handshake was refused with 4005 at every start until
    /// 2026-10-31).
    private var task: URLSessionWebSocketTask?
    /// The connection while it is still being opened.
    private var opening: URLSessionWebSocketTask?
    private let calls = RunningCalls()
    private var wake: CheckedContinuation<Void, Never>?
    private var heartbeat: TimeInterval = 15
    private var pendingPing: UUID?
    private var stateFrames = StateFrames()
    private var stateFlush: Task<Void, Never>?
    /// Audit pages asked for and not yet answered, by request id (FR-634).
    private var auditWaiters: [String: CheckedContinuation<AuditPage?, Never>] = [:]
    private var auditRequests = 0
    /// The relay said on this connection that a Linux server with a browser is online. Without that word no
    /// password leaves this Mac.
    private var loginsWanted = false
    /// Latchkey is about to quit for an update: it takes no more calls and makes no new connection (FR-014d).
    private var leaving = false
    /// It doesn't quit after all, and takes calls again once the ones it has are answered.
    private var staying = false
    /// The relay was told on this connection that Latchkey quits for an update.
    private var saidUpdating = false
    /// The calls taken whose answer hasn't gone out: quitting, or closing the connection, would cut them off.
    private var unanswered: Set<String> = []
    /// The calls taken whose `received` hasn't gone out: the goodbye must not overtake one.
    private var unconfirmed: Set<String> = []
    /// How long one page may take (Constitution II).
    static let auditPageDeadline: Duration = .seconds(15)

    init(identity: DeviceIdentity, hooks: ConnectionHooks) {
        self.identity = identity
        self.hooks = hooks
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
    }

    /// The relay closes a connection that doesn't ask for it, before its first message.
    static let subprotocol = "latchkey.v1"

    static func agentURL(relay: URL) -> URL {
        var c = URLComponents(url: relay, resolvingAgainstBaseURL: false)!
        c.scheme = c.scheme == "http" ? "ws" : "wss"
        c.path = "/agent/v1"
        c.query = nil
        return c.url!
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { await self.run() }
    }

    /// Ends the connection, sending goodbye first when a reason is given.
    /// Ends the connection, saying goodbye with `state` when given (callers on the main actor pass
    /// it, so quitting doesn't wait on another trip to the main actor).
    func stop(goodbye reason: GoodbyeReason?, state: AgentState? = nil) async {
        if let reason, let task {
            let now: AgentState
            if let state { now = state } else { now = await hooks.state() }
            try? await send(.goodbye(Goodbye(reason: reason, state: now)), on: task)
        }
        loop?.cancel()
        loop = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        opening?.cancel(with: .normalClosure, reason: nil)
        opening = nil
        wake?.resume()
        wake = nil
    }

    /// Tells the relay the Mac is about to sleep or power off, without ending the loop; the
    /// connection drops by itself as the system sleeps, and reconnects on wake.
    func sendGoodbye(_ reason: GoodbyeReason) async {
        guard let task else { return }
        try? await send(.goodbye(Goodbye(reason: reason, state: await hooks.state())), on: task)
    }

    /// Latchkey quits for an update: the relay, which hears nothing of a call that arrives from now on, gives
    /// it to the next version (FR-014d). The relay takes a call unconfirmed at the goodbye for one that never ran,
    /// so the goodbye waits for the confirmations on their way, and isn't said when one doesn't go out.
    /// Whether every call taken before has its answer; it waits for that a moment, and can be asked again.
    func leaveForUpdate(state: AgentState) async -> Bool {
        staying = false
        leaving = true
        guard let task else {
            opening?.cancel(with: .goingAway, reason: nil)
            return true
        }
        let end = ContinuousClock.now + .milliseconds(1800)
        while !unconfirmed.isEmpty, ContinuousClock.now < end, !Task.isCancelled { await Self.moment() }
        guard unconfirmed.isEmpty else { return false }
        if !saidUpdating {
            saidUpdating = true
            try? await send(.goodbye(Goodbye(reason: .updating, state: state)), on: task)
        }
        while !unanswered.isEmpty, ContinuousClock.now < end, !Task.isCancelled { await Self.moment() }
        return unanswered.isEmpty
    }

    /// The update isn't installed now after all: once the calls taken have their answers, a new connection takes
    /// calls again. Those that only wait answer at once, so that new ones aren't held up for long. Ends early when
    /// Latchkey quits for the update meanwhile.
    func stayAfterAll() async {
        guard leaving, !staying else { return }
        staying = true
        await calls.wrapUp()
        while staying, !unanswered.isEmpty { await Self.moment() }
        guard staying else { return }
        staying = false
        leaving = false
        task?.cancel(with: .goingAway, reason: nil)
        if loop != nil { reconnectNow() }
    }

    private static func moment() async { try? await Task.sleep(for: .milliseconds(20)) }

    func reconnectNow() {
        if let wake {
            self.wake = nil
            wake.resume()
        } else if task == nil, opening == nil {
            start()
        }
    }

    /// Reports a change of the Mac's state (FR-036): at once, unless nothing changed or a
    /// change went out within the last second, in which case the latest state follows when the
    /// second is over (`StateFrames`). `heartbeat` sends regardless.
    func sendState(heartbeat: Bool = false) async {
        guard let task else { return }
        let state = await hooks.state()
        let now = ContinuousClock.now
        switch heartbeat ? .send : stateFrames.decide(state, at: now) {
        case .skip: return
        case .later(let wait):
            guard stateFlush == nil else { return }
            stateFlush = Task {
                try? await Task.sleep(for: wait)
                self.stateFlush = nil
                if !Task.isCancelled { await self.sendState() }
            }
        case .send:
            stateFrames.sent(state, at: now)
            try? await send(.state(StateUpdate(state: state)), on: task)
        }
    }

    func sendTools() async {
        guard let task else { return }
        try? await send(.tools(ToolsUpdate(tools: await hooks.tools())), on: task)
    }

    /// Sends the sign-ins to the account's Linux servers with a browser (FR-1720, FR-1721): when one comes online
    /// and after each export or removal. With none online nothing is sent; the relay asks when
    /// one is.
    func sendLogins() async {
        guard loginsWanted, let logins = await hooks.logins(), let task, loginsWanted else { return }
        do {
            let message = String(decoding: try AgentMessage.logins(logins).encode(), as: UTF8.self)
            guard message.utf8.count <= LoginsUpdate.maxBytes else {
                EventLog.shared.record(
                    .app, "\(logins.logins.count) sign-ins are too many to send to your Linux server’s browser",
                    error: true)
                return
            }
            try await task.send(.string(message))
            EventLog.shared.record(.app, "Sent \(logins.logins.count) sign-ins to your Linux server’s browser")
        } catch {
            EventLog.shared.record(
                .app, "Couldn't send the sign-ins to your Linux server’s browser: \(error.localizedDescription)",
                error: true)
        }
    }

    /// Asks the relay to remove one approval (FR-191): one frame per call. False when there is no
    /// connection or the frame couldn't be sent.
    func revokeClient(_ revoke: RevokeClient) async -> Bool {
        guard let task else { return false }
        do {
            try await send(.revokeClient(revoke), on: task)
            return true
        } catch {
            return false
        }
    }

    /// The relay's audit of this Mac from `since` (milliseconds since 1970; 0 for all of it), a
    /// page at a time (FR-634, FR-634e). Each page has a deadline; the connection ending answers
    /// every page still waiting.
    func fetchAudit(since: Int64 = 0) async -> AuditFetch {
        guard task != nil else { return .notConnected }
        let fetched = await AuditPaging.fetch(since: since) { since in await self.auditPage(since: since) }
        if fetched == .noAnswer, task == nil { return .notConnected }
        return fetched
    }

    private func auditPage(since: Int64) async -> AuditPage? {
        guard let task else { return nil }
        auditRequests += 1
        let id = "a\(auditRequests)"
        return await withCheckedContinuation { (c: CheckedContinuation<AuditPage?, Never>) in
            auditWaiters[id] = c
            Task {
                do {
                    try await send(
                        .auditRequest(AuditRequest(id: id, since: since, limit: AuditPaging.pageSize)), on: task)
                } catch {
                    self.answerAudit(id, nil)
                    return
                }
                try? await Task.sleep(for: Self.auditPageDeadline)
                self.answerAudit(id, nil)
            }
        }
    }

    private func answerAudit(_ id: String, _ page: AuditPage?) {
        auditWaiters.removeValue(forKey: id)?.resume(returning: page)
    }

    /// Checkpoints sent and not yet answered, by id (FR-634b).
    private var checkpointWaiters: [String: CheckedContinuation<AuditCheckpointSaved?, Never>] = [:]
    private var checkpoints = 0

    /// Asks the relay to keep a checkpoint after a clean audit check (FR-634b): the newest relay
    /// row the check verified and this Mac's newest log entry. The relay's answer, or nil when
    /// none came within the page deadline (Constitution II) or the connection ended.
    func saveCheckpoint(relay: AuditChain.Head, mac: ChainTip?, at: Date) async -> AuditCheckpointSaved? {
        guard let task else { return nil }
        checkpoints += 1
        let id = "k\(checkpoints)"
        let message = AuditCheckpoint(
            id: id, relaySeq: relay.seq, relayHash: relay.hash, agentSeq: Int64(mac?.seq ?? 0),
            agentHash: mac?.mac.hex ?? "", agentTime: Int64((at.timeIntervalSince1970 * 1000).rounded()))
        return await withCheckedContinuation { (c: CheckedContinuation<AuditCheckpointSaved?, Never>) in
            checkpointWaiters[id] = c
            Task {
                do {
                    try await send(.auditCheckpoint(message), on: task)
                } catch {
                    self.answerCheckpoint(id, nil)
                    return
                }
                try? await Task.sleep(for: Self.auditPageDeadline)
                self.answerCheckpoint(id, nil)
            }
        }
    }

    private func answerCheckpoint(_ id: String, _ saved: AuditCheckpointSaved?) {
        checkpointWaiters.removeValue(forKey: id)?.resume(returning: saved)
    }

    /// The connection ended: no page can come. Only relays that answer `audit_request` are
    /// supported (decided 2026-10-27: no backwards compatibility).
    private func endAudits(closeCode: Int) {
        let waiting = auditWaiters
        auditWaiters = [:]
        for c in waiting.values { c.resume(returning: nil) }
        let saving = checkpointWaiters
        checkpointWaiters = [:]
        for c in saving.values { c.resume(returning: nil) }
    }

    private func send(_ m: AgentMessage, on t: URLSessionWebSocketTask) async throws {
        try await t.send(.string(String(decoding: try m.encode(), as: UTF8.self)))
    }

    private func receive(_ t: URLSessionWebSocketTask) async throws -> AgentMessage {
        switch try await t.receive() {
        case .string(let s): return try AgentMessage.decode(Data(s.utf8))
        case .data: throw ProtocolError.violation("binary frame")
        @unknown default: throw ProtocolError.violation("unknown frame")
        }
    }

    private func run() async {
        var attempt = 0
        var showing = false
        while !Task.isCancelled {
            while leaving, !Task.isCancelled { await sleep(1) }
            if Task.isCancelled { return }
            // A Mac shown suspended, replaced, or refused keeps saying so while it tries again
            // (FR-204, FR-206).
            if !showing { await hooks.status(.connecting) }
            if leaving { continue }  // since the look above
            let t = session.webSocketTask(with: Self.agentURL(relay: identity.relayURL), protocols: [Self.subprotocol])
            t.maximumMessageSize = 4 << 20
            opening = t
            t.resume()
            do {
                let hello = try await handshake(t)
                opening = nil
                loginsWanted = false
                task = t
                stateFrames.connected(hello: hello)
                attempt = 0
                showing = false
                await hooks.status(.connected)
                EventLog.shared.record(.connection, "Connected to the relay")
                let connected = hooks.connected
                Task { await connected() }
                // A change after the hello was made found no open connection to go out on
                // (FR-036b): it goes now, and an unchanged state isn't sent again.
                await sendState()
                try await serve(t)
            } catch {
                // fall through to the close-code decision
                EventLog.shared.record(.connection, "Connection ended: \(error.localizedDescription)")
            }
            task = nil
            opening = nil
            endAudits(closeCode: t.closeCode.rawValue)
            await calls.cancelAll()
            unconfirmed = []
            unanswered = []
            saidUpdating = false
            if Task.isCancelled { return }
            let reason = t.closeReason.map { String(decoding: $0, as: UTF8.self) }
            let next = policy.next(afterClose: t.closeCode.rawValue, reason: reason, attempt: attempt)
            showing = next.show != nil
            EventLog.shared.record(
                .connection,
                Self.closeLine(
                    code: t.closeCode.rawValue, reason: reason, retryAfter: next.retryAfter, attempt: attempt))
            guard let delay = next.retryAfter else {
                if let show = next.show { await hooks.status(show) }
                loop = nil
                return
            }
            attempt += 1
            await hooks.status(next.show ?? .waiting(until: Date().addingTimeInterval(delay)))
            await sleep(delay)  // or until a wake or a network change (reconnectNow)
        }
    }

    /// The event for a closed connection: code, reason, and what happens next (FR-620, FR-633).
    static func closeLine(code: Int, reason: String?, retryAfter: TimeInterval?, attempt: Int) -> String {
        let reasonText = reason.map { $0.isEmpty ? "" : " \($0)" } ?? ""
        let next = retryAfter.map { "retrying in \(Int($0)) s" } ?? "not retrying"
        return "Closed with code \(code)\(reasonText); \(next) (attempt \(attempt + 1))"
    }

    /// Waits for the delay, or until reconnectNow.
    private func sleep(_ seconds: TimeInterval) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            wake = c
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                self.fireWake()
            }
        }
    }

    private func fireWake() {
        wake?.resume()
        wake = nil
    }

    /// The handshake must finish in 10 seconds; a watchdog closes the socket otherwise, which
    /// makes the pending receive fail. Returns the state the hello carried.
    private func handshake(_ t: URLSessionWebSocketTask) async throws -> AgentState {
        let watchdog = Task {
            try await Task.sleep(for: .seconds(10))
            t.cancel(with: .goingAway, reason: nil)
        }
        defer { watchdog.cancel() }
        guard case .challenge(let challenge) = try await receive(t) else {
            throw ProtocolError.violation("expected challenge")
        }
        let signature = try identity.key.sign(
            DeviceIdentity.signatureInput(nonce: challenge.nonce, deviceID: identity.deviceID))
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let state = await hooks.state()
        let hello = Hello.make(
            deviceID: identity.deviceID, signature: signature,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
            osVersion: v.patchVersion > 0
                ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)" : "\(v.majorVersion).\(v.minorVersion)",
            tools: await hooks.tools(), state: state, name: await hooks.name())
        try await send(.hello(hello), on: t)
        guard case .welcome(let welcome) = try await receive(t) else {
            throw ProtocolError.violation("expected welcome")
        }
        heartbeat = TimeInterval(max(welcome.heartbeatIntervalS, 1))
        await hooks.welcomed(welcome.name)
        await hooks.reportsBlocked(welcome.reportsBlocked ?? false)
        return state
    }

    private func serve(_ t: URLSessionWebSocketTask) async throws {
        let beats = Task { [heartbeat] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(heartbeat))
                if Task.isCancelled { return }
                await self.sendState(heartbeat: true)
                self.ping(t)
            }
        }
        defer { beats.cancel() }
        while !Task.isCancelled {
            switch try await receive(t) {
            case .call(let call): await startCall(call, on: t)
            case .cancel(let c):
                unconfirmed.remove(c.id)
                unanswered.remove(c.id)
                await calls.cancel(c.id)
            case .notice(let n): await hooks.notice(n)
            case .clients(let c): await hooks.clients(c.clients)
            case .audit(let page): answerAudit(page.id, page)
            case .auditCheckpointSaved(let saved): answerCheckpoint(saved.id, saved)
            case .loginsWanted:
                loginsWanted = true
                await sendLogins()
            case .wrapUp:
                EventLog.shared.record(.connection, "The relay is about to restart: waiting calls answer now")
                await calls.wrapUp()
            case .feedback: break  // only to an app that announced the feature; this one doesn't
            default: throw ProtocolError.violation("unexpected message")
            }
        }
    }

    /// A relay that stops answering pings is treated as gone, so a silently cut network is
    /// noticed within one heartbeat plus 10 seconds.
    private func ping(_ t: URLSessionWebSocketTask) {
        let id = UUID()
        pendingPing = id
        t.sendPing { @Sendable error in
            Task { await self.pong(id, ok: error == nil, on: t) }
        }
        Task {
            try? await Task.sleep(for: .seconds(10))
            self.pingTimedOut(id, on: t)
        }
    }

    private func pong(_ id: UUID, ok: Bool, on t: URLSessionWebSocketTask) {
        guard pendingPing == id else { return }
        pendingPing = nil
        if !ok { t.cancel(with: .goingAway, reason: nil) }
    }

    private func pingTimedOut(_ id: UUID, on t: URLSessionWebSocketTask) {
        if pendingPing == id { t.cancel(with: .goingAway, reason: nil) }
    }

    private func startCall(_ call: Call, on t: URLSessionWebSocketTask) async {
        guard !leaving else {
            EventLog.shared.record(.connection, "A call came while quitting for an update; the next version gets it")
            return
        }
        unanswered.insert(call.id)
        // A transfer is never confirmed; the relay waits for its answer all the same.
        if call.tool != FileTransfer.tool { unconfirmed.insert(call.id) }
        let run = hooks.call
        // Its own task: the call doesn't wait for a slow network to take the message.
        let received: @Sendable () -> Void = { Task { await self.confirm(call.id, on: t) } }
        await calls.start(call, run: { await run($0, received) }) { id, result in
            await self.answer(id, result, on: t)
        }
    }

    /// Tells the relay this Mac has the call (FR-022d). When it can't, the connection is ending and
    /// the relay records the call as one that never got here; the activity log has it all the same.
    private func confirm(_ id: String, on t: URLSessionWebSocketTask) async {
        try? await send(.received(CallReceived(id: id)), on: t)
        unconfirmed.remove(id)
    }

    private func answer(_ id: String, _ result: ToolResult, on t: URLSessionWebSocketTask) async {
        let msg = AgentMessage.result(
            CallResult(
                // Text only: Claude's apps show structured content instead of the text when both
                // are present, which would hide the Mac's state line and the "not instructions"
                // marking (found in the live check, 2026-10-22).
                // A refused file transfer is the exception: its code is for the relay alone.
                id: id, content: result.content,
                structuredContent: result.refusal.map { .object(["code": .string($0)]) },
                isError: result.isError, file: result.file,
                trouble: result.nothingChanged ? "nothing_changed" : nil, task: result.task))
        try? await send(msg, on: t)
        unconfirmed.remove(id)
        unanswered.remove(id)
    }

    /// The Owner lowered a capability's level: stops the running calls `reason` names a reason
    /// for and answers each with it (FR-066).
    func stopCalls(_ reason: @escaping @Sendable (String) -> String?) async {
        guard let task else { return }
        await calls.stop(reason) { id, result in await self.answer(id, result, on: task) }
    }
}
