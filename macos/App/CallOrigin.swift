import Foundation

/// Where a call came from, beyond the Claude app's name (FR-637d): what Claude and its app say of
/// themselves, as the relay passed it on. For the Owner's own record; nothing decides anything by
/// it. All of it is text from the network: shown with `Text(verbatim:)`.
struct CallOrigin: Codable, Equatable, Sendable {
    /// Claude's own words for who is calling: the app, the computer, the task.
    var caller: String?
    /// The same for every call of one chat, as far as the app tells chats apart.
    var chat: String?
    /// Claude Code's id of the call, which its transcript on the computer it ran on holds too.
    var toolUse: String?
    var clientVersion: String?
    var userAgent: String?
    /// The names of what the app sent about itself, for finding what tells the apps apart.
    var metaKeys: [String]?

    enum CodingKeys: String, CodingKey {
        case caller, chat
        case toolUse = "tool_use"
        case clientVersion = "client_version"
        case userAgent = "user_agent"
        case metaKeys = "meta_keys"
    }

    /// Bounded before it is kept, like every name the relay supplies; the relay's own limits are
    /// the same or lower.
    var bounded: CallOrigin {
        func cut(_ s: String?, _ limit: Int) -> String? {
            s.flatMap { $0.isEmpty ? nil : AuditComparison.clip($0, limit: limit) }
        }
        return CallOrigin(
            caller: cut(caller, 200), chat: cut(chat, 64), toolUse: cut(toolUse, 128),
            clientVersion: cut(clientVersion, 64), userAgent: cut(userAgent, 200),
            metaKeys: metaKeys.map { $0.prefix(16).map { AuditComparison.clip($0) } })
    }

    var json: String? {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }
}

extension Activity {
    /// Who made the call, for the Owner: Claude's own words, else the app's name.
    var from: String? { origin?.caller ?? client }

    /// What is known of where the call came from, a line each, for the details pane.
    var originLines: [String] {
        var lines: [String] = []
        if let from { lines.append("From \(from)") }
        if let client, let origin {
            lines.append("Claude app: " + [client, origin.clientVersion].compactMap { $0 }.joined(separator: " "))
        }
        if let chat = origin?.chat { lines.append("Chat \(chat)") }
        if let id = origin?.toolUse { lines.append("Claude Code call \(id)") }
        if let agent = origin?.userAgent { lines.append("User agent: \(agent)") }
        return lines
    }
}
