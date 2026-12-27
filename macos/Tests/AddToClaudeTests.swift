import AppKit
import Foundation
import Testing

@testable import Latchkey

/// Connect Your AI, setup's last step (spec 001 FR-627, FR-628).
struct AddToClaudeTests {
    private func entry(_ host: String, _ redirect: String) -> ClientEntry {
        ClientEntry(id: UUID().uuidString, name: "Claude", host: host, redirect: redirect, approvedAt: Date())
    }

    @Test func linkOpensTheRelaysAccountPage() throws {
        let relay = try #require(URL(string: "https://relay.example.com"))
        #expect(AddToClaude.link(relay: relay).absoluteString == "https://relay.example.com/account")
        #expect(AddToClaude.connector(relay: relay) == "https://relay.example.com/mcp")
    }

    @Test func aTrailingSlashDoesNotDoubleUp() throws {
        let relay = try #require(URL(string: "https://relay.example.com/"))
        #expect(AddToClaude.connector(relay: relay) == "https://relay.example.com/mcp")
        #expect(AddToClaude.link(relay: relay).absoluteString == "https://relay.example.com/account")
    }

    @Test func notKnownUntilTheListArrives() {
        #expect(AddToClaude.step(entries: nil) == .unknown)
    }

    @Test func missingWithNoApprovalOrOnlyALocalProgram() {
        #expect(AddToClaude.step(entries: []) == .missing)
        #expect(AddToClaude.step(entries: [entry("claude.ai", ClientEntry.thisComputer)]) == .missing)
    }

    @Test func doneOnceAnyAIServiceHasAccess() {
        #expect(AddToClaude.step(entries: [entry("claude.ai", "claude.ai")]) == .done)
        #expect(AddToClaude.step(entries: [entry("example.com", "example.com")]) == .done)
    }

    @Test func copiesTheAddress() throws {
        let relay = try #require(URL(string: "https://relay.example.com"))
        let board = NSPasteboard.withUniqueName()  // never the Owner's own clipboard
        defer { board.releaseGlobally() }
        AddToClaude.copy(relay: relay, to: board)
        #expect(board.string(forType: .string) == "https://relay.example.com/mcp")
    }
}

// The requirements this file's tests cite (docs/requirements/; script/process-check).
// Validates: FR-627, FR-628
