import Foundation
import Network
import Testing

@testable import Latchkey

/// A relay on this Mac's loopback for `RelayConnection`: it answers the handshake, notes each
/// hello and state frame, can drop every connection (as a relay restart does), and can refuse
/// new ones (as an unreachable relay does). Only the agent protocol's handshake; no signature
/// check (the relay's own tests do that).
final class LoopbackRelay: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "loopback-relay")
    private let listener: NWListener
    private let heartbeat: Int
    private var open: [NWConnection] = []
    private var helloTimes: [ContinuousClock.Instant] = []
    private var stateTimes: [(ContinuousClock.Instant, Int)] = []
    private var refuse = false
    private var answers: [String] = []
    private var lists: [LoginsUpdate] = []

    init(heartbeat: Int) throws {
        self.heartbeat = heartbeat
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.setClientRequestHandler(DispatchQueue(label: "loopback-relay-upgrade")) { protocols, _ in
            // As the relay: nothing for a client that doesn't ask for its protocol.
            NWProtocolWebSocket.Response(
                status: protocols.contains("latchkey.v1") ? .accept : .reject, subprotocol: "latchkey.v1")
        }
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.requiredInterfaceType = .loopback
        listener = try NWListener(using: params, on: .any)
    }

    /// Starts listening; the relay's address.
    func start() async throws -> URL {
        let port = Locked<UInt16?>(nil)
        listener.stateUpdateHandler = { [listener] state in
            if case .ready = state { port.mutate { $0 = listener.port?.rawValue } }
        }
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        listener.start(queue: queue)
        for _ in 0..<500 where port.value == nil { try await Task.sleep(for: .milliseconds(10)) }
        return URL(string: "http://127.0.0.1:\(try #require(port.value))")!
    }

    func stop() {
        listener.cancel()
        dropAll()
    }

    /// Closes every connection without a word, as a relay that restarts does.
    func dropAll() {
        let all = lock.withLock { () -> [NWConnection] in
            defer { open = [] }
            return open
        }
        all.forEach { $0.cancel() }
    }

    /// Sends a call on every open connection.
    func call(_ id: String) {
        let call = Call(id: id, tool: "test", arguments: .object([:]), deadlineMS: 5000)
        for c in lock.withLock({ open }) { send(.call(call), on: c) }
    }

    /// Sends a message on every open connection.
    func tell(_ message: AgentMessage) { for c in lock.withLock({ open }) { send(message, on: c) } }

    /// Tells every open connection that a Linux server with a browser is online.
    func wantLogins() { for c in lock.withLock({ open }) { send(.loginsWanted, on: c) } }
    var logins: [LoginsUpdate] { lock.withLock { lists } }

    /// What came back for calls, in order: "received <id>" and "result <id>"; also "goodbye <reason>".
    var answered: [String] { lock.withLock { answers } }

    func refusing(_ on: Bool) { lock.withLock { refuse = on } }
    var hellos: [ContinuousClock.Instant] { lock.withLock { helloTimes } }
    var states: [(ContinuousClock.Instant, Int)] { lock.withLock { stateTimes } }

    private func accept(_ c: NWConnection) {
        if lock.withLock({ refuse }) {
            c.cancel()
            return
        }
        lock.withLock { open.append(c) }
        c.start(queue: queue)
        send(.challenge(Challenge(nonce: UUID().uuidString, serverTime: Date())), on: c)
        receive(on: c)
    }

    private func send(_ message: AgentMessage, on c: NWConnection) {
        guard let data = try? message.encode() else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "frame", metadata: [meta])
        c.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
    }

    private func receive(on c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil else { return }
            if let data, let message = try? AgentMessage.decode(data) {
                let now = ContinuousClock.now
                switch message {
                case .hello:
                    self.lock.withLock { self.helloTimes.append(now) }
                    self.send(.welcome(Welcome(heartbeatIntervalS: self.heartbeat, serverTime: Date())), on: c)
                case .state(let s): self.lock.withLock { self.stateTimes.append((now, s.state.batteryPercent)) }
                case .received(let r): self.lock.withLock { self.answers.append("received \(r.id)") }
                case .logins(let l): self.lock.withLock { self.lists.append(l) }
                case .goodbye(let g): self.lock.withLock { self.answers.append("goodbye \(g.reason.rawValue)") }
                case .result(let r): self.lock.withLock { self.answers.append("result \(r.id)") }
                default: break
                }
            }
            self.receive(on: c)
        }
    }
}

/// The real `RelayConnection` against a relay on the loopback (spec 001 FR-004, FR-036, SC-05):
/// it comes back by itself after the relay drops it, skips its wait when told the network
/// changed or the Mac woke, and reports the Mac's state on every heartbeat and on each change.
@Suite(.serialized) struct RelayConnectionTests {
    let relay: LoopbackRelay
    let battery = Locked(80)
    let statuses = Locked([ConnectionStatus]())

    init() throws { relay = try LoopbackRelay(heartbeat: 1) }

    /// `welcomed`: runs when the relay's welcome arrives, before the connection is open.
    /// `call`: runs a call, as the app does.
    func connection(
        to url: URL, welcomed: @escaping @Sendable () -> Void = {},
        call: @escaping @Sendable (Call, @escaping @Sendable () -> Void) async -> ToolResult = { _, _ in .text("unused")
        },
        logins: @escaping @Sendable () async -> LoginsUpdate? = { nil },
        status: @escaping @Sendable (ConnectionStatus) async -> Void = { _ in }
    ) -> RelayConnection {
        let identity = DeviceIdentity(relayURL: url, deviceID: "dev_test", key: SoftwareSigningKey())
        let battery = self.battery
        let statuses = self.statuses
        let hooks = ConnectionHooks(
            state: { StateFramesTests.state(battery.value) },
            tools: { [] },
            call: call,
            status: { s in
                statuses.mutate { $0.append(s) }
                await status(s)
            },
            notice: { _ in },
            welcomed: { _ in welcomed() },
            logins: logins)
        return RelayConnection(identity: identity, hooks: hooks)
    }

    var isConnected: Bool {
        statuses.value.contains {
            if case .connected = $0 { return true }
            return false
        }
    }

    func waitFor(_ seconds: Double, _ done: () -> Bool) async throws -> Bool {
        let end = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while ContinuousClock.now < end {
            if done() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return done()
    }

    // Validates: FR-004
    @Test func comesBackByItselfWhenTheRelayDropsIt() async throws {
        let url = try await relay.start()
        defer { relay.stop() }
        let c = connection(to: url)
        await c.start()
        #expect(try await waitFor(10) { relay.hellos.count == 1 }, "connected")
        relay.dropAll()
        #expect(try await waitFor(15) { relay.hellos.count == 2 }, "reconnected without being asked")
        await c.stop(goodbye: nil)
    }

    /// A wait between tries is cut short by a network change or a wake (`reconnectNow`, which
    /// AppModel calls for both): the Mac is back within 10 seconds of the relay being reachable.
    // Validates: FR-004, SC-05
    @Test func aNetworkChangeEndsTheWait() async throws {
        let url = try await relay.start()
        defer { relay.stop() }
        let c = connection(to: url)
        await c.start()
        #expect(try await waitFor(10) { relay.hellos.count == 1 })
        relay.refusing(true)
        relay.dropAll()
        // Refused tries back off 1, 2, 4 s…: wait for a wait of at least 3 s.
        let long = try await waitFor(30) {
            statuses.value.contains {
                if case .waiting(let until) = $0 { return until.timeIntervalSinceNow > 3 }
                return false
            }
        }
        #expect(long, "\(statuses.value)")
        relay.refusing(false)
        let back = ContinuousClock.now
        await c.reconnectNow()
        #expect(try await waitFor(10) { relay.hellos.count == 2 })
        let took = try #require(relay.hellos.last) - back
        #expect(took < .seconds(3), "back \(took) after the network returned; SC-05 allows 10 s")
        await c.stop(goodbye: nil)
    }

    /// The relay learns that the Mac has a call while the call still runs, so a call it never
    /// confirmed is one that never got here (2026-12-09: one sent as the network went away was
    /// reported as missing from the Mac's log).
    // Validates: FR-022e
    @Test func aCallIsConfirmedBeforeItEnds() async throws {
        let url = try await relay.start()
        defer { relay.stop() }
        let finish = Locked(false)
        let c = connection(
            to: url,
            call: { _, received in
                received()
                while !finish.value { try? await Task.sleep(for: .milliseconds(10)) }
                return .text("done")
            })
        await c.start()
        #expect(try await waitFor(10) { isConnected })
        relay.call("call_A")
        #expect(try await waitFor(10) { relay.answered == ["received call_A"] }, "\(relay.answered)")
        finish.mutate { $0 = true }
        #expect(try await waitFor(10) { relay.answered == ["received call_A", "result call_A"] }, "\(relay.answered)")
        await c.stop(goodbye: nil)
    }

    /// The relay is about to restart: a call that waits for a command answers at once, and the command goes on.
    // Validates: FR-014c
    @Test func aWaitingCallAnswersWhenTheRelayWrapsUp() async throws {
        let url = try await relay.start()
        defer { relay.stop() }
        let jobs = ShellJobs()
        let c = connection(
            to: url,
            call: { _, received in
                received()
                let s = try? await jobs.run("sleep 60", folder: nil, wait: .seconds(60))
                return .text(s?.finished == false ? "running" : "failed")
            })
        await c.start()
        #expect(try await waitFor(10) { isConnected })
        relay.call("call_A")
        #expect(try await waitFor(10) { relay.answered == ["received call_A"] }, "\(relay.answered)")
        relay.tell(.wrapUp)
        #expect(try await waitFor(5) { relay.answered.last == "result call_A" }, "\(relay.answered)")
        #expect(await jobs.isBusy(within: 0), "the command goes on")
        await jobs.stopAll()
        await c.stop(goodbye: nil)
    }

    /// Quitting for an update, the Mac takes no more calls and says nothing of them, so that the relay gives
    /// them to the next version; the one that runs is still answered.
    // Validates: FR-014d
    @Test func quittingForAnUpdateTakesNoMoreCalls() async throws {
        let url = try await relay.start()
        defer { relay.stop() }
        let finish = Locked(false)
        let c = connection(
            to: url,
            call: { _, received in
                received()
                while !finish.value { try? await Task.sleep(for: .milliseconds(10)) }
                return .text("done")
            })
        await c.start()
        #expect(try await waitFor(10) { isConnected })
        relay.call("call_A")
        #expect(try await waitFor(10) { relay.answered == ["received call_A"] }, "\(relay.answered)")
        _ = await c.leaveForUpdate(state: StateFramesTests.state(80))
        relay.call("call_B")
        try await Task.sleep(for: .milliseconds(300))
        finish.mutate { $0 = true }
        #expect(
            try await waitFor(10) {
                relay.answered == ["received call_A", "goodbye updating", "result call_A"]
            }, "\(relay.answered)")
        await c.stop(goodbye: nil)
    }

    /// A call taken as Latchkey was about to quit keeps the update back, and is still answered: only then does a
    /// new connection take calls again. Closing the old one at once cut the call off.
    // Validates: FR-014d
    @Test func anUpdateThatBacksOutCutsNoCallOff() async throws {
        let url = try await relay.start()
        defer { relay.stop() }
        let finish = Locked(false)
        let cut = Locked(false)
        let c = connection(
            to: url,
            call: { _, received in
                received()
                while !finish.value, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
                if Task.isCancelled { cut.mutate { $0 = true } }
                return .text("done")
            })
        await c.start()
        #expect(try await waitFor(10) { isConnected })
        relay.call("call_A")
        #expect(try await waitFor(10) { relay.answered == ["received call_A"] }, "\(relay.answered)")
        #expect(await c.leaveForUpdate(state: StateFramesTests.state(80)) == false, "a call has no answer yet")
        let staying = Task { await c.stayAfterAll() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!cut.value, "the call goes on")
        #expect(relay.hellos.count == 1)
        finish.mutate { $0 = true }
        #expect(try await waitFor(10) { relay.answered.last == "result call_A" }, "\(relay.answered)")
        await staying.value
        #expect(try await waitFor(15) { relay.hellos.count == 2 }, "takes calls again")
        await c.stop(goodbye: nil)
    }

    /// The update is tried again while the call that held it back is answered: once it is, Latchkey may quit, and
    /// the wait to take calls again ends.
    // Validates: FR-014d
    @Test func anUpdateTriedAgainGoesOnOnceTheCallIsAnswered() async throws {
        let url = try await relay.start()
        defer { relay.stop() }
        let finish = Locked(false)
        let c = connection(
            to: url,
            call: { _, received in
                received()
                while !finish.value { try? await Task.sleep(for: .milliseconds(10)) }
                return .text("done")
            })
        await c.start()
        #expect(try await waitFor(10) { isConnected })
        relay.call("call_A")
        #expect(try await waitFor(10) { relay.answered == ["received call_A"] }, "\(relay.answered)")
        #expect(await c.leaveForUpdate(state: StateFramesTests.state(80)) == false)
        let staying = Task { await c.stayAfterAll() }
        try await Task.sleep(for: .milliseconds(100))
        async let again = c.leaveForUpdate(state: StateFramesTests.state(80))
        try await Task.sleep(for: .milliseconds(100))
        finish.mutate { $0 = true }
        #expect(await again, "every call is answered")
        await staying.value
        try await Task.sleep(for: .milliseconds(300))
        #expect(relay.hellos.count == 1, "no new connection while quitting")
        #expect(relay.answered == ["received call_A", "goodbye updating", "result call_A"], "one goodbye")
        await c.stop(goodbye: nil)
    }

    /// Quitting for an update just before a try to connect: no connection is opened, since its calls would get no
    /// answer and no goodbye.
    // Validates: FR-014d
    @Test func quittingForAnUpdateOpensNoConnection() async throws {
        let url = try await relay.start()
        defer { relay.stop() }
        let leaving = Locked<RelayConnection?>(nil)
        let c = connection(
            to: url,
            status: { s in
                if case .connecting = s { _ = await leaving.value?.leaveForUpdate(state: StateFramesTests.state(80)) }
            })
        leaving.mutate { $0 = c }
        await c.start()
        try await Task.sleep(for: .milliseconds(700))
        #expect(relay.hellos.isEmpty)
        leaving.mutate { $0 = nil }
        await c.stayAfterAll()
        #expect(try await waitFor(10) { relay.hellos.count == 1 }, "back when the update wasn't installed")
        await c.stop(goodbye: nil)
    }

    /// A call taken just before: its confirmation goes out before the goodbye, or the relay would give the call to
    /// the next version too, and it would run twice.
    // Validates: FR-014d
    @Test func theGoodbyeForAnUpdateOvertakesNoConfirmation() async throws {
        let url = try await relay.start()
        defer { relay.stop() }
        let arrived = Locked(false)
        let c = connection(
            to: url,
            call: { _, received in
                arrived.mutate { $0 = true }
                try? await Task.sleep(for: .milliseconds(400))
                received()
                try? await Task.sleep(for: .milliseconds(400))
                return .text("done")
            })
        await c.start()
        #expect(try await waitFor(10) { isConnected })
        relay.call("call_A")
        #expect(try await waitFor(10) { arrived.value })
        _ = await c.leaveForUpdate(state: StateFramesTests.state(80))
        #expect(
            try await waitFor(10) { relay.answered == ["received call_A", "goodbye updating", "result call_A"] },
            "\(relay.answered)")
        await c.stayAfterAll()
        #expect(try await waitFor(15) { relay.hellos.count == 2 }, "back when the update wasn't installed")
        await c.stop(goodbye: nil)
    }

    /// Passwords leave the Mac only once the relay has said, on this connection, that a browser
    /// server is online; then at once, and again after each change.
    // Validates: FR-1720, FR-1721
    @Test func signInsGoOutOnlyWhenAServerWithABrowserIsOnline() async throws {
        let url = try await relay.start()
        defer { relay.stop() }
        let list = Locked<LoginsUpdate?>(nil)
        let c = connection(to: url, logins: { list.value })
        let first = LoginsUpdate(at: Date(timeIntervalSince1970: 1_800_000_000), logins: [SignInStoreTests.a])
        await c.start()
        #expect(try await waitFor(10) { isConnected })
        list.mutate { $0 = first }
        await c.sendLogins()
        try await Task.sleep(for: .milliseconds(300))
        #expect(relay.logins.isEmpty, "nobody asked")
        relay.wantLogins()
        #expect(try await waitFor(10) { relay.logins == [first] })
        let removed = LoginsUpdate(at: first.at + 60, logins: [])
        list.mutate { $0 = removed }
        await c.sendLogins()
        #expect(try await waitFor(10) { relay.logins == [first, removed] })
        relay.dropAll()
        #expect(try await waitFor(15) { relay.hellos.count == 2 })
        try await Task.sleep(for: .milliseconds(500))
        await c.sendLogins()
        try await Task.sleep(for: .milliseconds(300))
        #expect(relay.logins.count == 2, "a new connection asks anew")
        await c.stop(goodbye: nil)
    }

    // Validates: FR-036
    @Test func theStateGoesOutOnEveryHeartbeat() async throws {
        let url = try await relay.start()
        defer { relay.stop() }
        let c = connection(to: url)
        await c.start()
        #expect(try await waitFor(10) { relay.hellos.count == 1 })
        let connected = ContinuousClock.now
        #expect(try await waitFor(10) { relay.states.count >= 3 }, "heartbeats carry the state")
        let beats = relay.states.map(\.0)
        #expect(beats.first.map { $0 - connected < .seconds(3) } == true)
        for (a, b) in zip(beats, beats.dropFirst()) {
            #expect(b - a < .seconds(3), "once per 1 s heartbeat, give or take a loaded runner")
        }
        await c.stop(goodbye: nil)
    }

    /// With heartbeats far apart, a change still goes out at once.
    // Validates: FR-036
    @Test func aChangeGoesOutAtOnce() async throws {
        let slow = try LoopbackRelay(heartbeat: 60)
        let url = try await slow.start()
        defer { slow.stop() }
        let c = connection(to: url)
        await c.start()
        // Open, not only greeted: the relay notes the hello before the Mac has its welcome.
        #expect(try await waitFor(10) { isConnected })
        try await Task.sleep(for: .milliseconds(200))
        battery.mutate { $0 = 42 }
        let changed = ContinuousClock.now
        await c.sendState()
        #expect(try await waitFor(5) { slow.states.contains { $0.1 == 42 } })
        let first = try #require(slow.states.first { $0.1 == 42 }).0
        #expect(first - changed < .seconds(1), "not held for the next heartbeat")
        await c.stop(goodbye: nil)
    }

    /// A change after the hello was made and before the connection was open went out
    /// only with the next heartbeat: the change's report found no open connection, and the hello
    /// had carried the state from before it.
    // Validates: FR-036b
    @Test func aChangeWhileTheConnectionOpensGoesOutOnceItIsOpen() async throws {
        let slow = try LoopbackRelay(heartbeat: 60)
        let url = try await slow.start()
        defer { slow.stop() }
        let battery = self.battery
        // The change comes while the connection opens; its report then finds none open.
        let c = connection(to: url, welcomed: { battery.mutate { $0 = 42 } })
        await c.start()
        #expect(try await waitFor(10) { isConnected })
        #expect(try await waitFor(5) { slow.states.contains { $0.1 == 42 } }, "not held for the next heartbeat")
        #expect(slow.states.count == 1, "sent once: \(slow.states.map(\.1))")
        await c.stop(goodbye: nil)
    }
}
