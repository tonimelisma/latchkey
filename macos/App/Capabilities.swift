import Foundation

/// A tool's answer, as the agent protocol's result carries it. `activity`, when set, names a change
/// Claude made on the Mac ("Sent a message to Sarah"); it becomes a notification (FR-130).
struct ToolResult: Sendable, Equatable {
    var content: JSONValue
    var structuredContent: JSONValue?
    var isError: Bool
    var activity: String?
    /// What the call created ("the note “Plan”"), for the Left Behind list (FR-641).
    var made: String?
    /// Changes made along the way that happened whether or not the call itself succeeded (iCloud
    /// copies deleted, spec 007 FR-727): notified even when the answer is an error.
    var alsoDone: String?

    /// Adds a line of text at the end of the answer, on a line of its own (Claude's apps join
    /// text parts without a break).
    mutating func appendText(_ s: String) {
        guard case .array(var items) = content else { return }
        items.append(.object(["type": .string("text"), "text": .string("\n" + s)]))
        content = .array(items)
    }

    /// Puts a line of text before the answer's first text part.
    mutating func prependText(_ s: String) {
        guard case .array(var items) = content, case .object(var first)? = items.first,
            let text = first["text"]?.stringValue
        else { return }
        first["text"] = .string(s + text)
        items[0] = .object(first)
        content = .array(items)
    }

    /// The answer's text parts joined, for the Owner's notifications.
    var plainText: String {
        guard case .array(let items) = content else { return "" }
        return items.compactMap { $0["text"]?.stringValue }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func text(_ s: String, isError: Bool = false) -> ToolResult {
        ToolResult(content: .array([.object(["type": .string("text"), "text": .string(s)])]), isError: isError)
    }

    /// Text plus the same data as structured content.
    static func data(_ value: JSONValue, text: String? = nil) -> ToolResult {
        var r = ToolResult.text(text ?? value.jsonText)
        r.structuredContent = value
        return r
    }

    static func image(_ data: Data, mimeType: String) -> ToolResult {
        ToolResult(
            content: .array([
                .object([
                    "type": .string("image"), "data": .string(data.base64EncodedString()),
                    "mimeType": .string(mimeType),
                ])
            ]), isError: false)
    }
}

/// How much Claude may do with a capability (spec 002 FR-120).
enum AccessLevel: String, CaseIterable, Codable, Sendable {
    case off
    case readOnly = "read"
    case readWrite = "write"

    var title: String {
        switch self {
        case .off: "Off"
        case .readOnly: "Read Only"
        case .readWrite: "Read & Write"
        }
    }
}

typealias ToolHandler = @Sendable (JSONValue) async -> ToolResult

/// Tools the call being answered has, where an answer may name another tool: a tool the Owner
/// turned off or didn't set up is never mentioned (Constitution III).
enum CallTools {
    /// Whether `human_captcha` is among the tools of the call being answered.
    @TaskLocal static var humanCaptcha = false
}

/// A tool and the code that answers it.
struct ToolEntry: Sendable {
    var tool: Tool
    var handler: ToolHandler
    /// Whether the tool exists now, apart from its capability's level: one that needs something the
    /// Owner sets up (human_captcha's model and key) isn't there without it (Constitution III).
    var available: @Sendable () -> Bool = { true }
}

/// A group of tools the Owner allows as a whole, at a level.
struct Capability: Identifiable, Sendable {
    var id: String
    var title: String
    var summary: String
    var readTools: [ToolEntry]
    var writeTools: [ToolEntry]
    /// The levels the Owner can choose; shell offers only Off and On (spec 004 FR-308).
    var levels: [AccessLevel] = AccessLevel.allCases
    /// The name of the top level when it isn't "Read & Write".
    var onTitle: String?

    func title(for level: AccessLevel) -> String {
        level == .readWrite ? onTitle ?? level.title : level.title
    }

    func entries(at level: AccessLevel) -> [ToolEntry] { allowed(at: level).filter { $0.available() } }

    /// The level's tools, those not set up included.
    func allowed(at level: AccessLevel) -> [ToolEntry] {
        switch level {
        case .off: []
        case .readOnly: readTools
        case .readWrite:
            // A write tool replaces the read tool of its name: the same tool with more to it
            // (Notes and Messages read tools that a write tool extends).
            readTools.filter { r in !writeTools.contains { $0.tool.name == r.tool.name } } + writeTools
        }
    }
}

/// The capabilities and the Owner's level for each; only the tools of those levels exist for
/// Claude (Constitution III).
struct CapabilityRegistry: Sendable {
    static let notes = "notes"
    static let messages = "messages"
    static let whatsapp = "whatsapp"
    static let files = "files"
    static let shell = "shell"
    static let browser = "browser"
    static let computer = "computer"
    static let calendar = "calendar"
    static let reminders = "reminders"
    static let contacts = "contacts"
    static let location = "location"
    /// Spec 013: sign-in with the Owner's passwords, On by default (decided 2026-11-20).
    static let logins = "logins"
    /// Spec 008 FR-850: recent emails in Apple Mail, found, read, and archived (decided 2026-11-22).
    static let mail = "mail"
    static let all = [
        notes, messages, mail, whatsapp, files, shell, browser, logins, computer, calendar, reminders, contacts,
        location,
    ]
    /// Every capability starts fully on (spec 002 FR-121; specs 003–006, decided 2026-10-22; spec 007
    /// FR-741, decided 2026-10-26; spec 008 FR-830, decided 2026-10-29). A capability new in an update
    /// isn't among the stored levels, so it starts here too.
    static let defaultLevels = Dictionary(uniqueKeysWithValues: all.map { ($0, AccessLevel.readWrite) })

    let capabilities: [Capability]
    private(set) var levels: [String: AccessLevel]
    /// Tools offered whatever the levels: Latchkey's own log (FR-662). They read only
    /// Latchkey's own state, never the Owner's data, so no capability holds them.
    let always: [ToolEntry]

    init(capabilities: [Capability], levels: [String: AccessLevel], always: [ToolEntry] = []) {
        self.capabilities = capabilities
        self.levels = levels
        self.always = always
    }

    func level(_ id: String) -> AccessLevel { levels[id] ?? .off }

    mutating func setLevel(_ id: String, _ level: AccessLevel) { levels[id] = level }

    private var entries: [ToolEntry] { capabilities.flatMap { $0.entries(at: level($0.id)) } + always }

    var tools: [Tool] { entries.map(\.tool) }

    /// Why a running call of `tool` must stop: its capability is now off, or at a level without
    /// that tool. Nil while the tool is allowed (spec 001 FR-066).
    func stopReason(tool: String) -> String? {
        let allowed = capabilities.flatMap { $0.allowed(at: level($0.id)) } + always
        guard !allowed.contains(where: { $0.tool.name == tool }),
            let capability = capabilities.first(where: { c in
                (c.readTools + c.writeTools).contains { $0.tool.name == tool }
            })
        else { return nil }
        let now = level(capability.id)
        let change =
            now == .off ? "turned \(capability.title) off" : "set \(capability.title) to \(capability.title(for: now))"
        return
            "The Mac's owner \(change) in the Latchkey app while this was running, so it was stopped. It may not have finished."
    }

    func call(tool: String, arguments: JSONValue) async -> ToolResult {
        let offered = entries
        guard let entry = offered.first(where: { $0.tool.name == tool }) else {
            return .text("The tool \(tool) is turned off in the Latchkey app on this Mac.", isError: true)
        }
        let hasHumanCaptcha = offered.contains { $0.tool.name == "human_captcha" }
        return await CallTools.$humanCaptcha.withValue(hasHumanCaptcha) {
            await entry.handler(arguments)
        }
    }
}

extension Tool {
    /// A tool with the annotations Claude requires on every tool.
    static func make(
        _ name: String, title: String, description: String, input: [String: JSONValue] = [:],
        required: [String] = [], readOnly: Bool, destructive: Bool = false, openWorld: Bool = false,
        deadlineMS: Int = 10_000
    ) -> Tool {
        Tool(
            name: name, title: title, description: description,
            inputSchema: .object([
                "type": .string("object"), "properties": .object(input),
                "required": .array(required.map(JSONValue.string)), "additionalProperties": .bool(false),
            ]),
            outputSchema: nil,
            annotations: ToolAnnotations(
                title: title, readOnlyHint: readOnly, destructiveHint: destructive, openWorldHint: openWorld),
            meta: [Tool.deadlineKey: .number(Double(deadlineMS))])
    }
}

extension JSONValue {
    static func stringParam(_ description: String) -> JSONValue {
        .object(["type": .string("string"), "description": .string(description)])
    }
    static func integerParam(_ description: String) -> JSONValue {
        .object(["type": .string("integer"), "description": .string(description)])
    }
}
