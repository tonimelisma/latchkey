import AppKit

/// Connect Your AI, setup's last step (spec 001 FR-627, FR-628): opens the relay's
/// account page, which says how to add Latchkey to an AI service, and gives the address to add.
/// The Owner adds it there, signs in, and clicks Allow.
enum AddToClaude {
    /// The address the AI connects to: the relay's own address followed by /mcp.
    static func connector(relay: URL) -> String { base(relay) + "/mcp" }

    /// The relay's account page; signed out, the relay asks to sign in first.
    static func link(relay: URL) -> URL {
        // The relay's own address plus a fixed path always parses; the relay is the fallback.
        URL(string: base(relay) + "/account") ?? relay
    }

    private static func base(_ relay: URL) -> String {
        var base = relay.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        return base
    }

    /// Done while any AI service has access; a program on a computer doesn't count. Not known
    /// until the relay has sent the list.
    static func step(entries: [ClientEntry]?) -> SetupStep {
        guard let entries else { return .unknown }
        return entries.contains { !$0.isLocalProgram } ? .done : .missing
    }

    static func open(relay: URL) { NSWorkspace.shared.open(link(relay: relay)) }

    static func copy(relay: URL, to board: NSPasteboard = .general) {
        board.clearContents()
        board.setString(connector(relay: relay), forType: .string)
    }
}
