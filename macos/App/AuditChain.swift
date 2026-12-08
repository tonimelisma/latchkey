import CryptoKit
import Foundation

/// The relay's audit chain as the Mac checks it (FR-022c, FR-634d; agent-protocol.md, "Audit
/// chain" and "Checkpoints"). The same hash and rules as `agentproto.AuditHash` and
/// `agentproto.VerifyAuditChain` on the relay and the Linux agent; pure functions, tested in
/// AuditChainTests against the relay's fixed vector.
enum AuditChain {
    /// A place in the relay's chain of this Mac's rows: the row's number and hash (hex), and the
    /// relay's clock when the checkpoint naming it was saved (milliseconds since 1970; 0 when it
    /// isn't a saved checkpoint).
    struct Head: Equatable, Sendable, Codable {
        var seq: Int64
        var hash: String
        var time: Int64 = 0

        enum CodingKeys: String, CodingKey { case seq = "relay_seq", hash = "relay_hash", time = "relay_time" }

        /// No checkpoint yet.
        static let start = Head(seq: 0, hash: "")

        static func == (a: Head, b: Head) -> Bool { a.seq == b.seq && a.hash == b.hash }
    }

    /// Why the relay's pages don't hold together, in words for the check's event.
    struct Break: Error, Equatable, Sendable {
        var reason: String
    }

    static let label = "latchkey audit chain v1"

    /// A row's hash: SHA-256 over the label, the previous row's hash (32 zero bytes for the
    /// first), and the row's fields, each written as an 8-byte big-endian length and its bytes.
    static func hash(previous: Data?, _ r: AuditEntry) -> Data {
        var h = SHA256()
        func field(_ bytes: Data) {
            var n = UInt64(bytes.count).bigEndian
            h.update(data: Data(bytes: &n, count: 8))
            h.update(data: bytes)
        }
        func field(_ s: String) { field(Data(s.utf8)) }
        field(label)
        field(previous ?? Data(count: 32))
        field(String(r.seq ?? 0))
        field(r.callID)
        field(String(r.at))
        field(r.tool)
        field(r.surface ?? "")
        field(r.outcome.rawValue)
        field(String(r.durationMS))
        return Data(h.finalize())
    }

    /// Checks pages from the last checkpoint `from`: rows after it follow on one by one with the
    /// right hashes, its own row (if in the pages) still has its hash, no row at or before it
    /// started after it was saved, and no row comes twice. Rows still running (no `seq`) are left
    /// out. With no checkpoint (`.start`) pages that don't begin at row 1 have their first chained
    /// row taken as given. Returns the newest row: the next checkpoint.
    static func verify(from: Head, _ entries: [AuditEntry]) -> Result<Head, Break> {
        var after: [AuditEntry] = []
        var seen = Set<Int64>()
        for e in entries {
            guard let seq = e.seq, seq > 0 else { continue }
            guard seen.insert(seq).inserted else { return .failure(Break(reason: "the relay lists row \(seq) twice")) }
            if seq <= from.seq && e.at > from.time {
                return .failure(
                    Break(
                        reason:
                            "the relay's chain went back: row \(seq) is from after the last checkpoint at row \(from.seq)"
                    ))
            }
            if seq == from.seq && e.hash != from.hash {
                return .failure(Break(reason: "the relay's row \(seq) changed since the last checkpoint"))
            }
            if seq > from.seq { after.append(e) }
        }
        after.sort { ($0.seq ?? 0) < ($1.seq ?? 0) }
        var head = Head(seq: from.seq, hash: from.hash)
        var previous: Data?
        if from.seq > 0 {
            guard let p = Data(hex: from.hash), p.count == 32 else {
                return .failure(Break(reason: "the last checkpoint's hash isn't a 32-byte hash"))
            }
            previous = p
        } else if let first = after.first, let seq = first.seq, seq > 1 {
            guard let hash = first.hash, let p = Data(hex: hash), p.count == 32 else {
                return .failure(Break(reason: "the relay's row \(seq) has no 32-byte hash"))
            }
            head = Head(seq: seq, hash: hash)
            previous = p
            after.removeFirst()
        }
        for e in after {
            let seq = e.seq ?? 0
            guard seq == head.seq + 1 else {
                return .failure(Break(reason: "the relay's chain skips from row \(head.seq) to row \(seq)"))
            }
            let want = hash(previous: previous, e)
            guard want.hex == e.hash else {
                return .failure(Break(reason: "the relay's row \(seq) doesn't match its hash"))
            }
            head = Head(seq: seq, hash: want.hex)
            previous = want
        }
        return .success(head)
    }
}

extension Data {
    /// Lower-case hex.
    var hex: String { map { String(format: "%02x", $0) }.joined() }

    /// The bytes of lower-case hex; nil for anything else.
    init?(hex: String) {
        guard hex.count % 2 == 0, AuditCheckpointCheck.isHex(hex) else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<j], radix: 16) else { return nil }
            bytes.append(b)
            i = j
        }
        self.init(bytes)
    }
}
