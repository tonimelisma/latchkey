import Foundation
import Testing

@testable import Latchkey

/// The Mac's side of the checkpoints (FR-634b to FR-634f): where a check starts, what breaks it,
/// what the witness must match, and what is recorded.
struct AuditCheckpointTests {
    private static let t0 = Date(timeIntervalSince1970: 1_796_000_000)

    private static func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }

    private static func relay(_ id: String, _ at: Date, seq: Int64? = nil) -> AuditEntry {
        AuditEntry(callID: id, at: ms(at), tool: "shell_run", outcome: .ok, durationMS: 5, seq: seq)
    }

    /// A check from a checkpoint asks from 10 minutes before it, and compares only from there:
    /// a relay row a moment before the window that the Mac logged a moment later is kept, older
    /// rows and calls are left out. Validates: FR-634e
    @Test func checksStartAtTheLastCheckpoint() throws {
        let saved = Self.t0
        let from = try #require(
            AuditCheckpointRecord.windowStart(AuditChain.Head(seq: 9, hash: "", time: Self.ms(saved))))
        #expect(from == saved.addingTimeInterval(-600))
        #expect(
            AuditCheckpointRecord.since(AuditChain.Head(seq: 9, hash: "", time: Self.ms(saved))) == Self.ms(from)
                - 600_000)
        #expect(AuditCheckpointRecord.since(nil) == 0)

        let old = Self.relay("call_OLD", from.addingTimeInterval(-60))
        let edge = Self.relay("call_EDGE", from.addingTimeInterval(-0.2))
        let new = Self.relay("call_NEW", from.addingTimeInterval(60))
        let mac = [
            MacCall(callID: "call_OLDMAC", device: "", at: from.addingTimeInterval(-120)),
            MacCall(callID: "call_EDGE", device: "", at: from.addingTimeInterval(0.1)),
            MacCall(callID: "call_NEW", device: "", at: from.addingTimeInterval(60)),
        ]
        let w = AuditCheckpointRecord.window(relay: [old, edge, new], mac: mac, from: from)
        #expect(w.relay.map(\.callID) == ["call_EDGE", "call_NEW"])
        #expect(w.mac.map(\.callID) == ["call_EDGE", "call_NEW"])
        let all = AuditCheckpointRecord.window(relay: [old, edge, new], mac: mac, from: nil)
        #expect(all.relay.count == 3 && all.mac.count == 3, "no checkpoint: everything")
    }

    /// A break in the relay's chain makes the check fail and is named first; accepting it starts
    /// the next check afresh. Validates: FR-634d, FR-634f
    @Test func aBreakFailsTheCheckAndCanBeAccepted() throws {
        var c = AuditComparison()
        c.matched = 2
        #expect(c.allMatch)
        c.chainBreak = "the relay's row 3 changed since the last checkpoint"
        #expect(!c.allMatch)
        #expect(
            c.summary(tools: [:])
                == "Audit check: the relay's audit doesn't hold together: the relay's row 3 changed since the last checkpoint; 2 calls match"
        )
        let accepted = try #require(AuditAcceptance(accepting: c))
        #expect(accepted.resetCheckpoint)
        #expect(accepted.count == 0)
        #expect(AuditAcceptance.decode(accepted.arguments) == accepted, "a break alone is an acceptance")
        #expect(accepted.eventText.contains("the relay's audit not holding together (the relay's row 3 changed"))
        #expect(AuditAcceptance(accepting: AuditComparison()) == nil, "nothing to accept")
    }

    /// The relay's witness must be this Mac's own record of the last checkpoint, and the Mac's
    /// entry it names must still be in the log as the relay saw it. Validates: FR-634d
    @Test func theWitnessMustMatch() {
        let record = AuditChain.Head(seq: 4, hash: String(repeating: "cd", count: 32), time: 100)
        let mac = String(repeating: "ab", count: 32)
        func witness(relaySeq: Int64 = 4, agentSeq: Int64 = 41, agentHash: String = mac) -> AuditWitness {
            AuditWitness(
                relaySeq: relaySeq, relayHash: record.hash, agentSeq: agentSeq, agentHash: agentHash, agentTime: 90,
                relayTime: 100)
        }
        let entry = { (seq: Int64) -> Data? in seq == 41 ? Data(hex: mac) : nil }
        #expect(
            AuditCheckpointRecord.witnessProblem(record: nil, witness: witness(), macEntry: entry) == nil,
            "no record: nothing to hold it to")
        #expect(AuditCheckpointRecord.witnessProblem(record: record, witness: witness(), macEntry: entry) == nil)
        #expect(
            AuditCheckpointRecord.witnessProblem(record: record, witness: nil, macEntry: entry)
                == "the relay has no record of the last checkpoint")
        #expect(
            AuditCheckpointRecord.witnessProblem(record: record, witness: witness(relaySeq: 3), macEntry: entry)
                == "the relay's record of the last checkpoint isn't this Mac's")
        #expect(
            AuditCheckpointRecord.witnessProblem(record: record, witness: witness(agentSeq: 42), macEntry: entry)
                == "this Mac's log no longer has entry 42 as the relay saw it")
        #expect(
            AuditCheckpointRecord.witnessProblem(
                record: record, witness: witness(agentHash: String(repeating: "00", count: 32)), macEntry: entry)
                == "this Mac's log no longer has entry 41 as the relay saw it")
    }

    /// The record kept in the Mac's log after the relay saved a checkpoint, and its words, which
    /// name the clocks when they differ by over a minute. Validates: FR-634b, FR-634c
    @Test func theSavedCheckpointIsRecorded() throws {
        let head = AuditChain.Head(seq: 7, hash: String(repeating: "ef", count: 32))
        let saved = AuditCheckpointSaved(id: "k1", saved: true, relayTime: Self.ms(Self.t0))
        let r = AuditCheckpointRecord(relay: head, saved: saved, macSeq: 41)
        #expect(r.head == AuditChain.Head(seq: 7, hash: head.hash, time: Self.ms(Self.t0)))
        #expect(r.head.time == Self.ms(Self.t0))
        #expect(AuditCheckpointRecord.decode(r.arguments)?.head.time == Self.ms(Self.t0))
        #expect(AuditCheckpointRecord.decode("{\"missing_on_mac\":[]}") == nil)
        #expect(
            r.eventText(now: Self.t0.addingTimeInterval(30))
                == "Audit checkpoint saved: relay row 7, this Mac's entry 41")
        #expect(
            r.eventText(now: Self.t0.addingTimeInterval(-150))
                == "Audit checkpoint saved: relay row 7, this Mac's entry 41; this Mac's clock is 2 minutes behind the relay's"
        )
        #expect(
            r.eventText(now: Self.t0.addingTimeInterval(7200))
                == "Audit checkpoint saved: relay row 7, this Mac's entry 41; this Mac's clock is 2 hours ahead of the relay's"
        )
    }

    /// Paging starts where the check starts, and the relay's witness comes back with the
    /// entries. Validates: FR-634e
    @Test func pagingStartsAtSinceAndKeepsTheWitness() async {
        let a = Self.relay("call_A", Self.t0)
        let w = AuditWitness(relaySeq: 1, relayHash: "", agentSeq: 0, agentHash: "", agentTime: 0, relayTime: 0)
        let fetch = await AuditPaging.fetch(since: a.at - 5) { since in
            since == a.at - 5 ? AuditPage(id: "a", entries: [a], nextSince: nil, witness: w) : nil
        }
        guard case .entries(let all, let witness) = fetch else {
            Issue.record("no entries")
            return
        }
        #expect(all == [a])
        #expect(witness == w)
    }

    /// The Activity window's warning and the acceptance's confirmation name a break, alone or
    /// with missing calls. Validates: FR-634f
    @Test func theWindowNamesABreak() throws {
        var c = AuditComparison()
        c.chainBreak = "the relay's row 3 changed since the last checkpoint"
        #expect(
            ActivityFormat.auditWarning(c)
                == "The activity log and the relay disagree: the relay’s record of this Mac’s calls doesn’t hold together. Choose Latchkey Events to see which."
        )
        c.missingOnRelay = [MacCall(callID: "call_A", device: "", at: Self.t0)]
        #expect(
            ActivityFormat.auditWarning(c)
                == "The activity log and the relay disagree: the relay’s record of this Mac’s calls doesn’t hold together, and 1 call in this log isn’t in the relay’s record. Choose Latchkey Events to see which."
        )
        let message = try #require(ActivityFormat.acceptMessage(c))
        #expect(message.hasPrefix("Later checks won’t warn about the difference this check found"))
        #expect(message.contains("Later checks start again from the relay’s record as it is now."))
        c.missingOnRelay = []
        let alone = try #require(ActivityFormat.acceptMessage(c))
        #expect(
            alone.hasPrefix(
                "Later checks start again from the relay’s record as it is now, and will still warn about any new difference."
            ))
    }
}
