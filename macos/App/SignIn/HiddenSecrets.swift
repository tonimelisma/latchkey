import Foundation

/// The passwords and codes Latchkey typed for Claude, blanked out of every answer of the tools that
/// show web pages and out of problem reports (FR-1372). Blanked as an answer leaves, so it doesn't
/// matter how the page's words got into it (its text, a dialog, a file's name, an error). In memory
/// only. This keeps a page that shows what was typed from showing it to Claude; it can't stop one
/// that disguises it, which is the site the password belongs to.
final class HiddenSecrets: @unchecked Sendable {
    /// How long each is hidden: long enough for the page it was typed into. Past that a short one
    /// ("2024") is ordinary text again on other pages, where blanking it would show what it was.
    static let codeLife: TimeInterval = 600
    static let passwordLife: TimeInterval = 3600

    private let lock = NSLock()
    private var typed: [(value: String, until: Date)] = []

    /// One shorter than 4 characters isn't hidden: blanking it would blank ordinary words.
    func add(_ value: String, code: Bool, now: Date = Date()) {
        guard value.count >= 4 else { return }
        lock.withLock {
            typed.removeAll { $0.value == value || $0.until < now }
            typed.append((value, now + (code ? Self.codeLife : Self.passwordLife)))
        }
    }

    /// Whether anything is hidden now.
    var any: Bool { lock.withLock { typed.contains { $0.until >= Date() } } }

    func blanked(_ text: String, now: Date = Date()) -> String {
        let values = lock.withLock { typed.filter { $0.until >= now }.map(\.value) }
        // The longest first: blanking "abcd" in "abcdef" would leave "ef".
        return Set(values.flatMap(Self.forms)).sorted { $0.count > $1.count }
            .reduce(text) { $0.replacingOccurrences(of: $1, with: "•••") }
    }

    func blanked(_ r: ToolResult) -> ToolResult {
        guard case .array(let parts) = r.content else { return r }
        var out = r
        out.content = .array(
            parts.map { part in
                guard case .object(var o) = part, let text = o["text"]?.stringValue else { return part }
                o["text"] = .string(blanked(text))
                return .object(o)
            })
        return out
    }

    /// Every text in `value` but a screenshot's data, where a code's digits can stand by chance.
    func blanked(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let s): .string(blanked(s))
        case .array(let a): .array(a.map { blanked($0) })
        case .object(let o):
            .object(Dictionary(uniqueKeysWithValues: o.map { ($0, $0 == "screenshot" ? $1 : blanked($1)) }))
        default: value
        }
    }

    /// The secret as it is, and as an address, a form's query, a page's source and JSON write it.
    private static func forms(_ s: String) -> [String] {
        func percent(_ plain: String) -> String {
            s.addingPercentEncoding(
                withAllowedCharacters: CharacterSet(
                    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789" + plain)) ?? s
        }
        let html = s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let json = s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return [
            s, percent(""), percent("-_.!~*'()"), percent("-_.~"), percent("-_.~!$&'()*+,;=:@/?"),
            percent(" *-._").replacingOccurrences(of: " ", with: "+"), html,
            html.replacingOccurrences(of: "\"", with: "&quot;"), json,
        ]
    }
}
