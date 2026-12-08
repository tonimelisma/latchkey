import Foundation
import Testing

@testable import Latchkey

/// The relay's audit chain as the Mac checks it (FR-022c, FR-634d): the same hash and rules as
/// `agentproto.AuditHash` and `agentproto.VerifyAuditChain`.
struct AuditChainTests {
    private func row(_ seq: Int64, _ callID: String, at: Int64, outcome: AuditOutcome = .ok) -> AuditEntry {
        AuditEntry(callID: callID, at: at, tool: "shell_run", outcome: outcome, durationMS: 0, seq: seq)
    }

    private func chained(_ rows: [AuditEntry]) -> [AuditEntry] {
        var prev: Data?
        return rows.map { r in
            var r = r
            let h = AuditChain.hash(previous: prev, r)
            r.hash = h.hex
            prev = h
            return r
        }
    }

    /// The fixed vector of relay/agentproto's TestAuditHashVector. Validates: FR-022c
    @Test func hashMatchesTheRelaysVector() {
        let first = AuditChain.hash(
            previous: nil,
            AuditEntry(
                callID: "call_0123456789ABCDEFGHJKMNPQRS", at: 1_793_160_333_843, tool: "shell_run", outcome: .ok,
                durationMS: 733, seq: 1, surface: "Claude"))
        let second = AuditChain.hash(
            previous: first,
            AuditEntry(
                callID: "", at: 1_793_160_334_000, tool: "revoke_client", outcome: .error, durationMS: 0, seq: 2,
                surface: "Latchkey app"))
        #expect(first.hex == "fd63b3b5beacbf37cfffff4f2e88d4e8ae02a83fee08157083e3a2347050be05")
        #expect(second.hex == "b2c97650e0cfe82d095e4eb1323cfeee59db8bf165b10f37c9ac03e8e96b881e")
    }

    /// Validates: FR-634d
    @Test func verifiesFromACheckpoint() throws {
        let rows = chained([row(1, "call_A", at: 1), row(2, "call_B", at: 2), row(3, "call_C", at: 3, outcome: .error)])
        let running = AuditEntry(callID: "call_D", at: 4, tool: "shell_run", outcome: .error, durationMS: 0)

        var head = try AuditChain.verify(from: .start, rows + [running]).get()
        #expect(head == AuditChain.Head(seq: 3, hash: rows[2].hash!))
        head = try AuditChain.verify(from: AuditChain.Head(seq: 1, hash: rows[0].hash!, time: 1), [rows[2], rows[1]])
            .get()
        #expect(head.seq == 3)
        head = try AuditChain.verify(from: .start, Array(rows[1...])).get()
        #expect(head.seq == 3, "no checkpoint yet: the page's first row is taken as given")

        var edited = rows
        edited[1].outcome = .timeout
        #expect(AuditChain.verify(from: .start, edited).failure == "the relay's row 2 doesn't match its hash")
        #expect(
            AuditChain.verify(from: .start, [rows[0], rows[2]]).failure
                == "the relay's chain skips from row 1 to row 3")
        #expect(
            AuditChain.verify(from: AuditChain.Head(seq: 1, hash: rows[1].hash!, time: 1), rows).failure
                == "the relay's row 1 changed since the last checkpoint")
        #expect(
            AuditChain.verify(from: .start, rows + [rows[2]]).failure == "the relay lists row 3 twice")
        let rewound = chained([
            row(1, "call_A", at: 1), row(2, "call_B", at: 2), row(3, "call_C", at: 3), row(4, "call_E", at: 9),
        ])
        #expect(
            AuditChain.verify(
                from: AuditChain.Head(seq: 5, hash: String(repeating: "ab", count: 32), time: 5), [rewound[3]]
            )
            .failure == "the relay's chain went back: row 4 is from after the last checkpoint at row 5")
    }
}

extension Result where Failure == AuditChain.Break {
    fileprivate var failure: String? {
        if case .failure(let b) = self { return b.reason }
        return nil
    }
}
