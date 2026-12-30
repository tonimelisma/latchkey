import Foundation

// Messages of the agent protocol, v1 (docs/design/contracts/agent-protocol.md).

enum ProtocolError: Error, Equatable {
    case violation(String)  // the relay closes with 4005 for these
}

enum PowerSource: String, Codable, Sendable { case battery, ac, ups, unknown }
enum ThermalLevel: String, Codable, Sendable { case nominal, fair, serious, critical }

enum KeepAwake: String, Codable, Sendable {
    case on
    case offUser = "off_user"
    case offLowBattery = "off_low_battery"
    case offTooHot = "off_too_hot"
    case offHelperUnavailable = "off_helper_unavailable"
}

enum GoodbyeReason: String, Codable, Sendable {
    case lowBattery = "low_battery"
    case tooHot = "too_hot"
    case userQuit = "user_quit"
    case systemSleep = "system_sleep"
    case systemShutdown = "system_shutdown"
    case userDisconnected = "user_disconnected"
    /// Quitting for an update: the relay keeps new calls for the next version (FR-014d).
    case updating
}

/// The Mac's condition, sent in hello, state, and goodbye. Unknown values are sent as null.
struct AgentState: Codable, Equatable, Sendable {
    var batteryPercent: Int
    var powerSource: PowerSource
    var charging: Bool
    var timeRemainingMin: Int?
    var thermalState: ThermalLevel
    var lowPowerMode: Bool
    var lidClosed: Bool?
    var timeZone: String?
    var keepAwake: KeepAwake
    /// A Linux server's uptime (spec 010); a Mac never sends it, but the shared fixtures carry it.
    var uptimeS: Int64? = nil
    /// Whether the Mac's screen is locked (spec 001 FR-671); left out when not known.
    var screenLocked: Bool? = nil
    /// False on a Mac with no battery (a desktop or a virtual Mac), whose battery level means
    /// nothing then; left out on a Mac that has one (spec 001 FR-065a).
    var hasBattery: Bool? = nil
    /// The Owner's choice to share problem reports with Latchkey's developer (spec 014 FR-1400,
    /// FR-1403).
    var shareReports: Bool? = nil
    /// The Mac's room and load (spec 001 FR-065b); left out when not known.
    var health: Health? = nil
    var observedAt: Date

    enum CodingKeys: String, CodingKey {
        case batteryPercent = "battery_percent", powerSource = "power_source", charging
        case timeRemainingMin = "time_remaining_min", thermalState = "thermal_state"
        case lowPowerMode = "low_power_mode", lidClosed = "lid_closed", timeZone = "time_zone"
        case keepAwake = "keep_awake", uptimeS = "uptime_s", screenLocked = "screen_locked"
        case hasBattery = "has_battery"
        case shareReports = "share_reports", health, observedAt = "observed_at"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(batteryPercent, forKey: .batteryPercent)
        try c.encode(powerSource, forKey: .powerSource)
        try c.encode(charging, forKey: .charging)
        try c.encode(timeRemainingMin, forKey: .timeRemainingMin)  // null when nil
        try c.encode(thermalState, forKey: .thermalState)
        try c.encode(lowPowerMode, forKey: .lowPowerMode)
        try c.encode(lidClosed, forKey: .lidClosed)
        try c.encode(timeZone, forKey: .timeZone)
        try c.encode(keepAwake, forKey: .keepAwake)
        try c.encodeIfPresent(uptimeS, forKey: .uptimeS)  // left out when nil
        try c.encodeIfPresent(screenLocked, forKey: .screenLocked)
        try c.encodeIfPresent(hasBattery, forKey: .hasBattery)  // FR-065a: only "false" is ever sent
        try c.encodeIfPresent(shareReports, forKey: .shareReports)
        try c.encodeIfPresent(health, forKey: .health)
        try c.encode(observedAt, forKey: .observedAt)
    }
}

/// How much room a machine has and how busy it is (spec 001 FR-065b).
struct Health: Codable, Equatable, Sendable {
    struct Disk: Codable, Equatable, Sendable {
        var path: String
        var freeBytes: Int64
        var totalBytes: Int64

        enum CodingKeys: String, CodingKey {
            case path, freeBytes = "free_bytes", totalBytes = "total_bytes"
        }
    }

    var disks: [Disk]? = nil
    var memoryFreeBytes: Int64? = nil
    var memoryTotalBytes: Int64? = nil
    /// The last minute's load average.
    var load: Double? = nil
    var cpus: Int? = nil

    enum CodingKeys: String, CodingKey {
        case disks, memoryFreeBytes = "memory_free_bytes", memoryTotalBytes = "memory_total_bytes", load, cpus
    }
}

struct ToolAnnotations: Codable, Equatable, Sendable {
    var title: String?
    var readOnlyHint: Bool?
    var destructiveHint: Bool?
    var idempotentHint: Bool?
    var openWorldHint: Bool?
}

/// An MCP Tool, plus the latchkey/deadline_ms extension in _meta.
struct Tool: Codable, Equatable, Sendable {
    var name: String
    var title: String?
    var description: String?
    var inputSchema: JSONValue
    var outputSchema: JSONValue?
    var annotations: ToolAnnotations?
    var meta: [String: JSONValue]?

    enum CodingKeys: String, CodingKey {
        case name, title, description, inputSchema, outputSchema, annotations, meta = "_meta"
    }

    static let deadlineKey = "latchkey/deadline_ms"

    var deadlineMS: Int? {
        if case .number(let n) = meta?[Self.deadlineKey], n.isFinite { return Int(exactly: n.rounded()) }
        return nil
    }
}

struct Challenge: Codable, Sendable {
    var nonce: String; var serverTime: Date
    enum CodingKeys: String, CodingKey { case nonce, serverTime = "server_time" }
}

struct Hello: Codable, Sendable {
    var deviceID: String
    var signature: String
    var appVersion: String
    var osVersion: String
    var tools: [Tool]
    /// Only on the wire: `encode` and `decode` keep the file tools in `tools` (`FileTools`).
    var fileTools: [Tool]? = nil
    var state: AgentState
    /// Optional things this app understands; a relay that doesn't know the field ignores it.
    var features: [String]?
    /// "mac" for this app; a Linux server sends "linux" (spec 010).
    var kind: String?
    /// The name the Mac asks to be shown by to Claude; the relay keeps it unique (spec 010 FR-1002).
    var name: String?
    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id", signature, appVersion = "app_version", osVersion = "os_version", tools, state
        case fileTools = "file_tools"
        case features, kind, name
    }

    /// `clients`: send the list of Claude apps with access, and keep it current (FR-190, FR-192).
    /// `audit`: answer `audit_request` with this Mac's audit (FR-634).
    /// Reports no longer come to the Mac (spec 014, replacing spec 001 FR-692, FR-693): the
    /// feedback feature isn't announced, so no relay sends them.
    /// `report_part`: answer the relay's `latchkey_report_part` call with this Mac's part of a
    /// problem report (spec 014 FR-1443).
    /// `received`: confirm each call this Mac gets (FR-022d).
    /// `logins`: send this Mac's sign-ins when the relay says a Linux server's browser is online (FR-1720).
    /// `tasks`: make tasks of long work, and answer for them (FR-1076).
    /// `wrap_up`: answer the calls that only wait when the relay is about to restart (FR-014c).
    static let supportedFeatures = [
        "clients", "audit", AuditCheckpointCheck.feature, ReportPart.feature, CallReceived.feature,
        LoginsUpdate.feature, WorkTask.feature, WrapUp.feature,
    ]

    /// The hello this app sends: always with the features it supports, its kind, and its name.
    static func make(
        deviceID: String, signature: String, appVersion: String, osVersion: String, tools: [Tool], state: AgentState,
        name: String? = nil
    ) -> Hello {
        Hello(
            deviceID: deviceID, signature: signature, appVersion: appVersion, osVersion: osVersion, tools: tools,
            state: state, features: supportedFeatures, kind: "mac", name: name)
    }
}

struct Welcome: Codable, Sendable {
    var heartbeatIntervalS: Int; var serverTime: Date
    /// The name the relay kept for this Mac, when the hello asked for one (spec 010 FR-1002).
    var name: String?
    /// The relay's operator blocks forwarding problem reports (spec 014 FR-1415a).
    var reportsBlocked: Bool?
    /// Only to a Linux server: a Mac tells its Owner of long commands itself (spec 010 FR-1037).
    var tellsFinished: Bool?
    enum CodingKeys: String, CodingKey {
        case heartbeatIntervalS = "heartbeat_interval_s", serverTime = "server_time", name
        case reportsBlocked = "reports_blocked", tellsFinished = "tells_finished"
    }
}

struct StateUpdate: Codable, Sendable { var state: AgentState }
struct ToolsUpdate: Codable, Sendable {
    var tools: [Tool]
    var fileTools: [Tool]? = nil  // as Hello's
    enum CodingKeys: String, CodingKey { case tools, fileTools = "file_tools" }
}

/// On the wire the file tools have a list of their own. A relay from before file transfers ignores
/// that field; in the list it knows, it would show Claude two tools that can only fail.
enum FileTools {
    static let names: Set = ["files_get", "files_put"]

    static func split(_ all: [Tool]) -> (tools: [Tool], files: [Tool]?) {
        let files = all.filter { names.contains($0.name) }
        return (all.filter { !names.contains($0.name) }, files.isEmpty ? nil : files)
    }

    static func join(_ tools: [Tool], _ files: [Tool]?) throws -> [Tool] {
        guard (files ?? []).allSatisfy({ names.contains($0.name) }) else {
            throw ProtocolError.violation("file_tools has another tool")
        }
        return tools + (files ?? [])
    }
}

struct Progress: Codable, Sendable {
    var id: String
    var progress: Double
    var total: Double?
    var message: String?
}

struct CallResult: Codable, Sendable {
    var id: String
    var content: JSONValue
    var structuredContent: JSONValue?
    var isError: Bool
    /// The file a `files_get` offers; nil in every other result.
    var file: OfferedFile? = nil
    /// "nothing_changed": the page was the same after a click (FR-1470).
    var trouble: String? = nil
    /// The work that goes on after this answer, or the one the relay asked about.
    var task: WorkTask? = nil
    enum CodingKeys: String, CodingKey {
        case id, content, structuredContent = "structured_content", isError = "is_error", file, trouble, task
    }
}

/// A file `files_get` offers ("File transfers" in agent-protocol.md).
struct OfferedFile: Codable, Equatable, Sendable {
    /// The full path, which the relay gives back when it asks for the bytes.
    var path: String
    var name: String
    var mimeType: String
    var size: Int64
    var modifiedAt: Date
    /// This Mac's own mark of the file's state; any change to the file changes it.
    var version: String
    /// base64url without padding; nil when the checksum would have taken too long.
    var sha256: String?
    enum CodingKeys: String, CodingKey {
        case path, name, mimeType = "mime_type", size, modifiedAt = "modified_at", version, sha256
    }
}

/// The relay's part of a `files_put` call; never taken from the app's arguments.
struct PutStage: Codable, Equatable, Sendable {
    /// "check" before the bytes are sent, "finish" once they are here.
    var stage: String
    /// The arrived file; nil for an empty one, which has no bytes to send.
    var upload: String?
}

struct Goodbye: Codable, Sendable { var reason: GoodbyeReason; var state: AgentState }

struct Call: Codable, Sendable {
    var id: String
    var tool: String
    var arguments: JSONValue
    var deadlineMS: Int
    /// The Claude app that made the call, as the relay records it (FR-637); nil or "" when the
    /// relay doesn't know or is older. Text from the network: shown with `Text(verbatim:)`.
    var client: String?
    /// What else the relay knows of where the call came from (FR-637d); nil from an older relay.
    var origin: CallOrigin?
    /// The relay's part of a `files_put`; nil in every other call.
    var put: PutStage? = nil
    /// True when the AI's app takes a task for work that outlasts the call.
    var task: Bool? = nil
    enum CodingKeys: String, CodingKey {
        case id, tool, arguments, deadlineMS = "deadline_ms", client, origin, put, task
    }
}

struct Cancel: Codable, Sendable { var id: String; var reason: String }
struct Notice: Codable, Sendable {
    var kind: String
    var at: Date
    /// For `client_authorized`: the client's name.
    var client: String?
    /// For `command_finished`: the server's name, and the command that ended there (spec 010 FR-1037).
    var machine: String?
    var command: CommandFinished?
}

/// A long command that ended by itself: its first line, how long it ran, and its exit status.
struct CommandFinished: Codable, Equatable, Sendable {
    /// How long a command runs before its end is told to the Owner (spec 004 FR-340).
    static let long: TimeInterval = 5 * 60
    var command: String
    var seconds: Int
    var exit: Int

    init(command: String, seconds: Int, exit: Int) {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = String(text.prefix { !$0.isNewline })
        let short = line.prefix(199)
        self.command = short.count < text.count ? short + "…" : line
        self.seconds = seconds
        self.exit = exit
    }

    /// The notification: plain text, since the command and the name come from elsewhere.
    func told(machine: String?) -> (title: String, body: String) {
        let time = Duration.seconds(seconds).formatted(
            .units(allowed: [.hours, .minutes], width: .wide, maximumUnitCount: 2))
        let place = machine.map { " on \($0)" } ?? ""
        let title = exit == 0 ? "Command finished\(place)" : "Command ended with an error\(place)"
        return (title, "After \(time)\(exit == 0 ? "" : ", exit status \(exit)"): \(command)")
    }
}

/// One approval the Owner gave on the relay's Allow page that still works (FR-190). `name` and
/// `host` are text from the network: shown as plain text only (see `ClientAccess.swift`).
struct ClientEntry: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var host: String
    /// A host, or `thisComputer` for a program that signed in on a computer (Claude Code).
    var redirect: String
    var approvedAt: Date
    var lastUsedAt: Date?

    static let thisComputer = "this computer"
    static let maxIDLength = 64
    static let maxEntries = 50

    enum CodingKeys: String, CodingKey {
        case id, name, host, redirect, approvedAt = "approved_at", lastUsedAt = "last_used_at"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(host, forKey: .host)
        try c.encode(redirect, forKey: .redirect)
        try c.encode(approvedAt, forKey: .approvedAt)
        try c.encode(lastUsedAt, forKey: .lastUsedAt)  // null when never used
    }

    /// 1 to 64 characters of A-Z, a-z, 0-9, "_" and "-".
    static func isValid(id: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        return !id.isEmpty && id.unicodeScalars.count <= maxIDLength && id.unicodeScalars.allSatisfy(allowed.contains)
    }
}

/// Relay → app: the full list, newest approval first; replaces the one before (FR-192).
struct ClientsUpdate: Codable, Equatable, Sendable { var clients: [ClientEntry] }

/// App → relay: remove this approval (FR-191). The relay answers with the new `clients` list.
struct RevokeClient: Codable, Equatable, Sendable { var id: String }

/// App → relay: a page of the relay's audit of this Mac (FR-634). `since` is in milliseconds
/// since 1970, inclusive; `limit` 1 to 1000.
struct AuditRequest: Codable, Equatable, Sendable {
    var id: String
    var since: Int64
    var limit: Int
}

enum AuditOutcome: String, Codable, Sendable {
    case ok, error, timeout
    /// The call never reached the Mac: not expected in its log.
    case offline
}

/// One row of the relay's audit: metadata only.
struct AuditEntry: Codable, Equatable, Sendable {
    /// "" for a call from before call ids (FR-632).
    var callID: String
    /// Milliseconds since 1970.
    var at: Int64
    var tool: String
    var outcome: AuditOutcome
    var durationMS: Int64
    /// The row's place in this Mac's chain on the relay and its hash in hex (FR-022c); nil while
    /// the call is still running.
    var seq: Int64? = nil
    var hash: String? = nil
    /// The Claude app, which the hash covers.
    var surface: String? = nil

    enum CodingKeys: String, CodingKey {
        case callID = "call_id", at, tool, outcome, durationMS = "duration_ms", seq, hash, surface
    }

    var date: Date { Date(timeIntervalSince1970: Double(at) / 1000) }
}

/// Relay → app: the answer to an `audit_request`, oldest first.
struct AuditPage: Codable, Equatable, Sendable {
    var id: String
    var entries: [AuditEntry]
    /// The `since` of the next page; nil when there are no more.
    var nextSince: Int64?
    /// The relay's last checkpoint for this Mac (FR-634b); only to an app that announced
    /// `audit_checkpoint`, nil before its first.
    var witness: AuditWitness? = nil

    enum CodingKeys: String, CodingKey { case id, entries, nextSince = "next_since", witness }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(entries, forKey: .entries)
        try c.encode(nextSince, forKey: .nextSince)  // null on the last page
        try c.encodeIfPresent(witness, forKey: .witness)
    }
}

/// The relay's last checkpoint for this Mac (FR-634b): the relay row the Mac verified then and
/// the Mac's own newest entry, hashes in hex, with both clocks in milliseconds since 1970.
struct AuditWitness: Codable, Equatable, Sendable {
    var relaySeq: Int64
    var relayHash: String
    var agentSeq: Int64
    var agentHash: String
    var agentTime: Int64
    var relayTime: Int64

    enum CodingKeys: String, CodingKey {
        case relaySeq = "relay_seq", relayHash = "relay_hash", agentSeq = "agent_seq", agentHash = "agent_hash"
        case agentTime = "agent_time", relayTime = "relay_time"
    }
}

/// App → relay: keep this checkpoint (FR-634b): the relay row the Mac verified last (0 and ""
/// before the relay had one) and the Mac's newest entry, at the Mac's clock.
struct AuditCheckpoint: Codable, Equatable, Sendable {
    var id: String
    var relaySeq: Int64
    var relayHash: String
    var agentSeq: Int64
    var agentHash: String
    var agentTime: Int64

    enum CodingKeys: String, CodingKey {
        case id, relaySeq = "relay_seq", relayHash = "relay_hash", agentSeq = "agent_seq", agentHash = "agent_hash"
        case agentTime = "agent_time"
    }
}

/// Relay → app: whether the relay kept the checkpoint, and its clock when it answered.
struct AuditCheckpointSaved: Codable, Equatable, Sendable {
    var id: String
    var saved: Bool
    var relayTime: Int64

    enum CodingKeys: String, CodingKey { case id, saved, relayTime = "relay_time" }
}

/// One report Claude filed with the relay's feedback tool (spec 001 FR-690, FR-693).
struct FeedbackReport: Codable, Equatable, Sendable {
    var id: String
    var at: Date
    var client: String
    var machine: String
    var summary: String
    var details: String

    static let maxSummary = 500
    static let maxDetails = 20_000
    static let maxName = 200
    static let maxReports = 50

    /// "fb_" and 26 characters of the call id alphabet.
    static func isValid(id: String) -> Bool {
        id.utf8.count == 29 && id.hasPrefix("fb_")
            && id.dropFirst(3).allSatisfy { "0123456789ABCDEFGHJKMNPQRSTVWXYZ".contains($0) }
    }

    var isValid: Bool {
        Self.isValid(id: id) && !summary.isEmpty && summary.count <= Self.maxSummary && details.count <= Self.maxDetails
            && client.count <= Self.maxName && machine.count <= Self.maxName
    }
}

/// Relay → app: reports to save, oldest first.
struct FeedbackMessage: Codable, Equatable, Sendable {
    var reports: [FeedbackReport]
}

/// App → relay: the Mac has this call, and its activity log will show it whatever happens next
/// (FR-022d).
struct CallReceived: Codable, Equatable, Sendable {
    /// In `hello`'s features: this app sends `received` for each call.
    static let feature = "received"

    var id: String
}

/// App → relay: every sign-in this Mac holds, for the account's Linux servers with a browser, in place of the
/// list they have. Sent only after the relay's `logins_wanted` (docs/design/linux-browser.md).
struct LoginsUpdate: Codable, Equatable, Sendable {
    /// In `hello`'s features: this app answers `logins_wanted`.
    static let feature = "logins"
    /// The largest message the relay takes.
    static let maxBytes = 4 << 20

    /// When the Owner handed them over or removed them: a server keeps the newer of two lists.
    var at: Date
    var logins: [SavedSignIn]
}

/// App → relay: the reports it saved.
struct FeedbackSaved: Codable, Equatable, Sendable {
    var ids: [String]
}

enum AgentMessage: Sendable {
    case challenge(Challenge), hello(Hello), welcome(Welcome), state(StateUpdate), tools(ToolsUpdate)
    case progress(Progress), result(CallResult), goodbye(Goodbye), call(Call), cancel(Cancel), notice(Notice)
    case clients(ClientsUpdate), revokeClient(RevokeClient), commandFinished(CommandFinished)
    case auditRequest(AuditRequest), audit(AuditPage)
    case auditCheckpoint(AuditCheckpoint), auditCheckpointSaved(AuditCheckpointSaved)
    case feedback(FeedbackMessage), feedbackSaved(FeedbackSaved)
    case received(CallReceived)
    case loginsWanted, logins(LoginsUpdate), wrapUp

    var type: String {
        switch self {
        case .challenge: "challenge"
        case .hello: "hello"
        case .welcome: "welcome"
        case .state: "state"
        case .tools: "tools"
        case .progress: "progress"
        case .result: "result"
        case .goodbye: "goodbye"
        case .call: "call"
        case .cancel: "cancel"
        case .notice: "notice"
        case .clients: "clients"
        case .revokeClient: "revoke_client"
        case .commandFinished: "command_finished"
        case .auditRequest: "audit_request"
        case .audit: "audit"
        case .auditCheckpoint: "audit_checkpoint"
        case .auditCheckpointSaved: "audit_checkpoint_saved"
        case .feedback: "feedback"
        case .feedbackSaved: "feedback_saved"
        case .received: "received"
        case .loginsWanted: "logins_wanted"
        case .logins: "logins"
        case .wrapUp: WrapUp.feature
        }
    }

    private struct Envelope: Decodable { var type: String? }

    static func decode(_ data: Data) throws -> AgentMessage {
        let dec = Self.decoder
        guard let env = try? dec.decode(Envelope.self, from: data), let type = env.type else {
            throw ProtocolError.violation("not a message object")
        }
        do {
            switch type {
            case "challenge": return .challenge(try dec.decode(Challenge.self, from: data))
            case "hello":
                var h = try dec.decode(Hello.self, from: data)
                (h.tools, h.fileTools) = (try FileTools.join(h.tools, h.fileTools), nil)
                if let kind = h.kind, kind != "mac", kind != "linux" {
                    throw ProtocolError.violation("unknown machine kind")
                }
                try validate(tools: h.tools)
                return .hello(h)
            case "welcome": return .welcome(try dec.decode(Welcome.self, from: data))
            case "state": return .state(try dec.decode(StateUpdate.self, from: data))
            case "tools":
                var t = try dec.decode(ToolsUpdate.self, from: data)
                (t.tools, t.fileTools) = (try FileTools.join(t.tools, t.fileTools), nil)
                try validate(tools: t.tools)
                return .tools(t)
            case "progress": return .progress(try dec.decode(Progress.self, from: data))
            case "result": return .result(try dec.decode(CallResult.self, from: data))
            case "goodbye": return .goodbye(try dec.decode(Goodbye.self, from: data))
            case "call": return .call(try dec.decode(Call.self, from: data))
            case "cancel": return .cancel(try dec.decode(Cancel.self, from: data))
            case "notice": return .notice(try dec.decode(Notice.self, from: data))
            case "clients":
                let c = try dec.decode(ClientsUpdate.self, from: data)
                try validate(clients: c.clients)
                return .clients(c)
            case "revoke_client":
                let r = try dec.decode(RevokeClient.self, from: data)
                guard ClientEntry.isValid(id: r.id) else { throw ProtocolError.violation("invalid client id") }
                return .revokeClient(r)
            case "command_finished": return .commandFinished(try dec.decode(CommandFinished.self, from: data))
            case "audit_request": return .auditRequest(try dec.decode(AuditRequest.self, from: data))
            case "audit": return .audit(try dec.decode(AuditPage.self, from: data))
            case "audit_checkpoint":
                let k = try dec.decode(AuditCheckpoint.self, from: data)
                guard AuditCheckpointCheck.isValid(k) else { throw ProtocolError.violation("invalid audit_checkpoint") }
                return .auditCheckpoint(k)
            case "audit_checkpoint_saved":
                return .auditCheckpointSaved(try dec.decode(AuditCheckpointSaved.self, from: data))
            case "feedback":
                let f = try dec.decode(FeedbackMessage.self, from: data)
                guard f.reports.count <= FeedbackReport.maxReports, f.reports.allSatisfy(\.isValid) else {
                    throw ProtocolError.violation("invalid feedback")
                }
                return .feedback(f)
            case "feedback_saved":
                let f = try dec.decode(FeedbackSaved.self, from: data)
                guard f.ids.count <= FeedbackReport.maxReports, f.ids.allSatisfy(FeedbackReport.isValid(id:)) else {
                    throw ProtocolError.violation("invalid feedback id")
                }
                return .feedbackSaved(f)
            case "received":
                let r = try dec.decode(CallReceived.self, from: data)
                guard !r.id.isEmpty else { throw ProtocolError.violation("received needs an id") }
                return .received(r)
            case "logins_wanted": return .loginsWanted
            case WrapUp.feature: return .wrapUp
            case "logins":
                let l = try dec.decode(LoginsUpdate.self, from: data)
                guard l.logins.allSatisfy({ !$0.site.isEmpty }) else {
                    throw ProtocolError.violation("a sign-in without a site")
                }
                return .logins(l)
            default: throw ProtocolError.violation("unknown message type \(type)")
            }
        } catch let e as ProtocolError {
            throw e
        } catch {
            throw ProtocolError.violation("\(type): \(error)")
        }
    }

    func encode() throws -> Data {
        let enc = Self.encoder
        let body: Data
        switch self {
        case .challenge(let m): body = try enc.encode(m)
        case .hello(var m):
            (m.tools, m.fileTools) = FileTools.split(m.tools)
            body = try enc.encode(m)
        case .welcome(let m): body = try enc.encode(m)
        case .state(let m): body = try enc.encode(m)
        case .tools(var m):
            (m.tools, m.fileTools) = FileTools.split(m.tools)
            body = try enc.encode(m)
        case .progress(let m): body = try enc.encode(m)
        case .result(let m): body = try enc.encode(m)
        case .goodbye(let m): body = try enc.encode(m)
        case .call(let m): body = try enc.encode(m)
        case .cancel(let m): body = try enc.encode(m)
        case .notice(let m): body = try enc.encode(m)
        case .clients(let m): body = try enc.encode(m)
        case .revokeClient(let m): body = try enc.encode(m)
        case .commandFinished(let m): body = try enc.encode(m)
        case .auditRequest(let m): body = try enc.encode(m)
        case .audit(let m): body = try enc.encode(m)
        case .auditCheckpoint(let m): body = try enc.encode(m)
        case .auditCheckpointSaved(let m): body = try enc.encode(m)
        case .feedback(let m): body = try enc.encode(m)
        case .feedbackSaved(let m): body = try enc.encode(m)
        case .received(let m): body = try enc.encode(m)
        case .loginsWanted, .wrapUp: body = Data("{}".utf8)
        case .logins(let m): body = try enc.encode(m)
        }
        guard var object = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw ProtocolError.violation("message did not encode as an object")
        }
        object["type"] = type
        return try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
    }

    /// Same rules as the relay: valid unique names, none reserved, object input and output schemas.
    static func validate(tools: [Tool]) throws {
        var seen = Set<String>()
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-")
        for t in tools {
            guard !t.name.isEmpty, t.name.count <= 128, t.name.unicodeScalars.allSatisfy(allowed.contains) else {
                throw ProtocolError.violation("invalid tool name")
            }
            // laptop_status and machines are the relay's own tools (spec 010 FR-1006).
            let reserved = [
                "laptop_status", "machines", "feedback", ReportPart.tool, FileTransfer.tool, WorkTask.getTool,
                WorkTask.cancelTool,
            ]
            guard !reserved.contains(t.name) else {
                throw ProtocolError.violation("reserved tool name")
            }
            guard seen.insert(t.name).inserted else { throw ProtocolError.violation("duplicate tool \(t.name)") }
            guard t.inputSchema["type"] == .string("object") else {
                throw ProtocolError.violation("inputSchema must be an object")
            }
            // The relay adds these to every tool and takes them out of its calls (spec 010, FR-637a).
            for name in ["machine", "caller"] where t.inputSchema["properties"]?[name] != nil {
                throw ProtocolError.violation("tool \(t.name): the input property \(name) is the relay's")
            }
            if let out = t.outputSchema, out["type"] != .string("object") {
                throw ProtocolError.violation("outputSchema must be an object")
            }
        }
    }

    /// At most 50 entries, each with a well-formed id that appears once. Missing fields already
    /// failed to decode.
    static func validate(clients: [ClientEntry]) throws {
        guard clients.count <= ClientEntry.maxEntries else { throw ProtocolError.violation("too many clients") }
        var seen = Set<String>()
        for c in clients {
            guard ClientEntry.isValid(id: c.id) else { throw ProtocolError.violation("invalid client id") }
            guard seen.insert(c.id).inserted else { throw ProtocolError.violation("duplicate client id") }
        }
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.withoutEscapingSlashes]
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let s = try decoder.singleValueContainer().decode(String.self)
            let plain = ISO8601DateFormatter()
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = plain.date(from: s) ?? fractional.date(from: s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad date \(s)"))
        }
        return d
    }()
}

/// The rules `audit_checkpoint` must meet (agent-protocol.md, "Checkpoints"), as the relay
/// checks them: hex hashes, the relay's 32 bytes and only with its number, the Mac's with its.
enum AuditCheckpointCheck {
    /// In `hello`'s features: this app sends `audit_checkpoint` and reads the witness (FR-634b).
    static let feature = "audit_checkpoint"

    static func isValid(_ k: AuditCheckpoint) -> Bool {
        guard k.relaySeq >= 0, k.agentSeq >= 0, k.agentTime >= 0, !k.id.isEmpty, k.id.utf8.count <= 128 else {
            return false
        }
        guard (k.relaySeq == 0) == k.relayHash.isEmpty, k.relayHash.isEmpty || k.relayHash.count == 64 else {
            return false
        }
        guard (k.agentSeq == 0) == k.agentHash.isEmpty, k.agentHash.count <= 128 else { return false }
        return isHex(k.relayHash) && isHex(k.agentHash)
    }

    static func isHex(_ s: String) -> Bool {
        s.count % 2 == 0 && s.unicodeScalars.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }
}
