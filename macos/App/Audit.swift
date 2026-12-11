import Foundation

// The comparison of the Mac's activity log with the relay's audit of this Mac, by call id
// (spec 001 FR-634, agent-protocol.md "Audit comparison"). No AppKit and no storage here: the
// rules are pure functions, unit-tested in AuditTrailTests.

/// One action in the Mac's log that carries a call id, from the fields kept in the clear.
struct MacCall: Equatable, Sendable {
    var callID: String
    /// The device ID the call came through; "" when not known.
    var device: String
    var at: Date
}

/// What fetching the relay's audit gave.
enum AuditFetch: Equatable, Sendable {
    /// The entries, and the relay's last checkpoint for this Mac (FR-634b) when it sent one.
    case entries([AuditEntry], witness: AuditWitness? = nil)
    /// A page didn't come within its deadline (Constitution II).
    case noAnswer
    /// A page larger than asked for, with an entry from before its `since`, or whose `next_since`
    /// doesn't move on past its newest entry; or more entries than the Mac collects in all.
    case badAnswer
    case notConnected

    /// The event's text when the comparison couldn't be made; nil when it could.
    var problem: String? {
        switch self {
        case .entries: nil
        case .noAnswer: "Audit check not possible: the relay didn't answer"
        case .badAnswer: "Audit check not possible: the relay's answer was malformed"
        case .notConnected: "Audit check not possible: not connected to the relay"
        }
    }
}

/// Asks for the relay's audit a page at a time, from the start, until the last page.
enum AuditPaging {
    static let pageSize = 1000
    /// A million calls: far beyond any Mac, and an end however the relay answers.
    static let maxEntries = 1_000_000

    /// `page(since)` is one request for at most `limit` entries, nil when it got no answer in
    /// time. The relay's answers are checked before anything is kept (security review,
    /// 2026-10-27): a page larger than asked for, an entry from before `since`, or a next page
    /// that doesn't start after the newest entry (and after `since`) is a malformed answer, so a
    /// relay can't make the Mac collect without end or loop over pages it already has; and no
    /// more than `maxEntries` are collected in all.
    static func fetch(
        since start: Int64 = 0, limit: Int = pageSize, maxEntries: Int = maxEntries,
        _ page: @Sendable (Int64) async -> AuditPage?
    ) async -> AuditFetch {
        var all: [AuditEntry] = []
        var since = start
        var witness: AuditWitness?
        // Empty pages that keep moving on would never end either.
        for _ in 0...(maxEntries / max(limit, 1) + 1) {
            guard let answer = await page(since) else { return .noAnswer }
            guard answer.entries.count <= limit, answer.entries.allSatisfy({ $0.at >= since }),
                answer.entries.allSatisfy({ $0.callID.isEmpty || AuditComparison.isValidCallID($0.callID) })
            else {
                return .badAnswer
            }
            guard all.count + answer.entries.count <= maxEntries else { return .badAnswer }
            all += answer.entries
            witness = answer.witness ?? witness
            guard let next = answer.nextSince else { return .entries(all, witness: witness) }
            let newest = answer.entries.map(\.at).max() ?? since
            guard next > since, next > newest else { return .badAnswer }
            since = next
        }
        return .badAnswer
    }
}

/// The result of comparing the two sides.
struct AuditComparison: Equatable, Sendable {
    /// Calls on both sides.
    var matched = 0
    /// Calls the Mac got (any outcome but `offline`, FR-022d) that aren't in the Mac's log.
    var missingOnMac: [AuditEntry] = []
    /// Calls in the Mac's log that aren't in the relay's audit.
    var missingOnRelay: [MacCall] = []
    /// Left out and counted: calls from before call ids (the relay's rows with no id, the Mac's
    /// actions without one or with an id of the older per-connection kind such as "c_1").
    var beforeCallIDs = 0
    /// Left out and counted: the Mac's calls through an earlier pairing (another device ID, so
    /// in another device's audit on the relay).
    var otherPairings = 0
    /// Left out and counted: calls on one side only that are still running, or recent enough to be.
    var stillRunning = 0
    /// Ids recorded more than once in the Mac's log, and listed more than once by the relay: each
    /// call has one id, so a repeat is a discrepancy (security review, 2026-10-27).
    var twiceOnMac: [String] = []
    var twiceOnRelay: [String] = []
    /// Calls on the relay only that an app from before FR-666 cut off by quitting while they ran
    /// (FR-668): that app didn't record such calls. Named, not counted as missing.
    var cutOffByOldQuit: [AuditEntry] = []
    /// Left out and counted: differences of the kind and side the Owner accepted them for (FR-639).
    var acceptedEarlier = 0

    /// Why the relay's audit doesn't hold together (its chain or its record of the last
    /// checkpoint, FR-634d); nil when it does, or when the relay sent no chain.
    var chainBreak: String?

    var allMatch: Bool {
        missingOnMac.isEmpty && missingOnRelay.isEmpty && twiceOnMac.isEmpty && twiceOnRelay.isEmpty
            && chainBreak == nil
    }

    /// Since FR-632 every call id is `call_` and 1 to 64 letters or digits (the relay makes 26
    /// base32 characters). Ids are compared whole, never cut, so this bound is checked instead.
    static func isValidCallID(_ id: String) -> Bool {
        id.wholeMatch(of: /call_[0-9A-Za-z]{1,64}/) != nil
    }

    /// A call on one side only this recent may still be running or not yet recorded on the
    /// other: the relay caps a call's deadline at 200 seconds (ADR 0233), and a call the relay
    /// gave up on can finish on the Mac a little later.
    static let grace: TimeInterval = 300

    /// Ids the relay makes since FR-632: `call_` and random base32.
    static func isGlobal(_ id: String) -> Bool { id.hasPrefix("call_") }

    /// When the first app that stores call ids (0.8.24) connected to the relay that makes them:
    /// 2026-10-28 05:38:15 UTC. Calls before it ran on an app that couldn't store ids. The
    /// exemption below never reaches past this moment, so a log wiped and refilled later can't
    /// excuse anything (security review, 2026-10-27).
    static let callIDSwitchOver = Date(timeIntervalSince1970: 1_793_165_895)

    /// How far apart the Mac's and the relay's clocks may be when a quit is matched to a call.
    static let clockSlack: TimeInterval = 5

    /// When an older app's quit must have begun to explain a call missing on the Mac (FR-668):
    /// while the call ran, from its start to the relay recording its end (the connection
    /// closing), with `clockSlack` either side.
    static func quitWindow(_ r: AuditEntry) -> ClosedRange<Date> {
        let end = r.date.addingTimeInterval(Double(max(0, r.durationMS)) / 1000)
        return r.date.addingTimeInterval(-clockSlack)...end.addingTimeInterval(clockSlack)
    }

    /// `oldQuits`: when apps from before FR-666 began to quit (their "Quitting" event in the
    /// Mac's own log, `ActivityReader.oldQuits`). A relay call missing on the Mac that didn't end
    /// with the Mac's answer (`error` or `timeout`) and during which such a quit began was cut
    /// off by it, and is named apart instead of as missing.
    ///
    /// `accepted`: the Owner's acceptances read from the Mac's log (FR-638). A difference of the
    /// kind and side an id was accepted for is counted, not listed (FR-639); an accepted id that
    /// turns up on its missing side simply matches.
    ///
    /// `running`: the calls this Mac is running now, recorded when they end, however long they take.
    static func compare(
        relay: [AuditEntry], mac: [MacCall], macWithoutIDs: Int, device: String, now: Date,
        grace: TimeInterval = AuditComparison.grace, switchOver: Date = AuditComparison.callIDSwitchOver,
        oldQuits: [Date] = [], accepted: [AuditAcceptance] = [], running: Set<String> = []
    ) -> AuditComparison {
        var c = AuditComparison()
        let ok = AuditAcceptance.Sets(accepted)
        c.beforeCallIDs = macWithoutIDs
        let recent = now.addingTimeInterval(-grace)
        var macIDs = Set<String>()
        // Sets, not list scans: the relay can send up to a million entries (security review).
        var seenTwiceOnMac = Set<String>()
        var seenTwiceOnRelay = Set<String>()
        var macCalls: [MacCall] = []
        for m in mac {
            if !isGlobal(m.callID) {
                c.beforeCallIDs += 1
            } else if !m.device.isEmpty && m.device != device {
                c.otherPairings += 1
            } else if macIDs.insert(m.callID).inserted {
                macCalls.append(m)
            } else if seenTwiceOnMac.insert(m.callID).inserted {
                if ok.twiceOnMac.contains(m.callID) { c.acceptedEarlier += 1 } else { c.twiceOnMac.append(m.callID) }
            }
        }
        // The Mac's first call with an id (this pairing): relay calls missing from the Mac before
        // it were made while the Mac's app couldn't store ids yet (the switch-over, 2026-10-27).
        // A wiped log has none, so then nothing is left out. Removing entries to move it breaks
        // the tamper chain (FR-612).
        let firstMacID = macCalls.map(\.at).min().map { min($0, switchOver) }
        var relayIDs = Set<String>()
        for r in relay where r.outcome != .offline {
            guard !r.callID.isEmpty else {
                c.beforeCallIDs += 1
                continue
            }
            guard relayIDs.insert(r.callID).inserted else {
                if seenTwiceOnRelay.insert(r.callID).inserted {
                    if ok.twiceOnRelay.contains(r.callID) {
                        c.acceptedEarlier += 1
                    } else {
                        c.twiceOnRelay.append(r.callID)
                    }
                }
                continue
            }
            if macIDs.contains(r.callID) {
                c.matched += 1
            } else if r.date > recent || running.contains(r.callID) {
                c.stillRunning += 1
            } else if let firstMacID, r.date < firstMacID {
                c.beforeCallIDs += 1
            } else if r.outcome == .error || r.outcome == .timeout,
                case let window = quitWindow(r), oldQuits.contains(where: { window.contains($0) })
            {
                c.cutOffByOldQuit.append(r)
            } else if ok.missingOnMac.contains(r.callID) {
                c.acceptedEarlier += 1
            } else {
                c.missingOnMac.append(r)
            }
        }
        // A call the relay recorded as offline never reached the Mac; one the Mac has anyway is
        // still the relay's, so it isn't missing there.
        let offline = Set(relay.filter { $0.outcome == .offline }.map(\.callID))
        for m in macCalls where !relayIDs.contains(m.callID) && !offline.contains(m.callID) {
            if m.at > recent {
                c.stillRunning += 1
            } else if ok.missingOnRelay.contains(m.callID) {
                c.acceptedEarlier += 1
            } else {
                c.missingOnRelay.append(m)
            }
        }
        return c
    }

    /// How many missing calls an event names per side; the rest are counted. The event is kept
    /// forever and its ids come from the relay, so neither may make it huge (security review,
    /// 2026-10-27).
    static let namedPerSide = 20

    /// A relay-supplied value (call id, tool, Claude app name) cut to `limit` characters.
    /// Bounded in Unicode scalars and bytes, not characters: one character can carry thousands of
    /// combining marks (security review, 2026-10-27). At most `limit` scalars and 4 bytes for each.
    static func clip(_ s: String, limit: Int = 64) -> String {
        guard s.unicodeScalars.count > limit || s.utf8.count > 4 * limit else { return s }
        var kept = String.UnicodeScalarView()
        var bytes = 0
        for scalar in s.unicodeScalars {
            let size = String(scalar).utf8.count
            guard kept.count < limit - 1, bytes + size <= 4 * limit - 3 else { break }  // room for "…" (3 bytes)
            kept.append(scalar)
            bytes += size
        }
        return String(kept) + "…"
    }

    static func listed(_ items: [String]) -> String {
        let named = items.prefix(namedPerSide).joined(separator: ", ")
        return items.count > namedPerSide ? named + ", and \(items.count - namedPerSide) more" : named
    }

    /// The event's text, naming the missing calls (up to `namedPerSide` per side); `tools` names
    /// the Mac's missing ones.
    func summary(tools: [String: String]) -> String {
        let format = ISO8601DateFormatter()
        var parts: [String] = []
        if let chainBreak { parts.append("the relay's audit doesn't hold together: \(Self.clip(chainBreak))") }
        let calls = matched == 1 ? "1 call matches" : "\(matched) calls match"
        if matched == 0 && allMatch {
            parts.append("no calls to compare")
        } else {
            parts.append(allMatch ? "all \(calls)" : calls)
        }
        if !missingOnMac.isEmpty {
            parts.append(
                "missing on the Mac: "
                    + Self.listed(
                        missingOnMac.map {
                            "\(Self.clip($0.callID)) (\(Self.clip($0.tool)), \(format.string(from: $0.date)))"
                        }))
        }
        if !missingOnRelay.isEmpty {
            parts.append(
                "missing on the relay: "
                    + Self.listed(
                        missingOnRelay.map {
                            "\(Self.clip($0.callID)) (\(Self.clip(tools[$0.callID] ?? "unknown tool")), \(format.string(from: $0.at)))"
                        }))
        }
        if !cutOffByOldQuit.isEmpty {
            parts.append(
                (cutOffByOldQuit.count == 1
                    ? "1 call not on the Mac because Latchkey quit during it"
                    : "\(cutOffByOldQuit.count) calls not on the Mac because Latchkey quit during each")
                    + ", before it recorded such calls: "
                    + Self.listed(
                        cutOffByOldQuit.map {
                            "\(Self.clip($0.callID)) (\(Self.clip($0.tool)), \(format.string(from: $0.date)))"
                        }))
        }
        if !twiceOnMac.isEmpty { parts.append("recorded twice on the Mac: " + Self.listed(twiceOnMac)) }
        if !twiceOnRelay.isEmpty { parts.append("listed twice by the relay: " + Self.listed(twiceOnRelay)) }
        if beforeCallIDs > 0 {
            parts.append("\(Self.count(beforeCallIDs)) from before call ids left out")
        }
        if otherPairings > 0 {
            parts.append(
                otherPairings == 1
                    ? "1 call from an earlier pairing left out"
                    : "\(otherPairings) calls from earlier pairings left out")
        }
        if stillRunning > 0 { parts.append("\(Self.count(stillRunning)) still running left out") }
        if acceptedEarlier > 0 { parts.append("\(Self.count(acceptedEarlier)) accepted earlier left out") }
        return "Audit check: " + parts.joined(separator: "; ")
    }

    private static func count(_ n: Int) -> String { n == 1 ? "1 call" : "\(n) calls" }
}

/// The Owner's acceptance of the differences the latest check reported (FR-638): the call ids,
/// by the kind and side of difference each was. Recorded as an audit event whose arguments are
/// this as JSON, so it sits in the log's chain (FR-612) like every other entry and is never
/// changed or removed; later comparisons read every such event back (FR-639).
struct AuditAcceptance: Codable, Equatable, Sendable {
    var missingOnMac: [String] = []
    var missingOnRelay: [String] = []
    var twiceOnMac: [String] = []
    var twiceOnRelay: [String] = []
    /// The check's break in the relay's audit (FR-634d) the Owner accepted; nil when none. The
    /// next check then starts afresh, with no checkpoint to hold the relay to (FR-634f).
    var chainBreak: String?

    var resetCheckpoint: Bool { chainBreak != nil }

    enum CodingKeys: String, CodingKey {
        case missingOnMac = "missing_on_mac", missingOnRelay = "missing_on_relay", twiceOnMac = "twice_on_mac"
        case twiceOnRelay = "twice_on_relay", chainBreak = "chain_break"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        missingOnMac = try c.decode([String].self, forKey: .missingOnMac)
        missingOnRelay = try c.decode([String].self, forKey: .missingOnRelay)
        twiceOnMac = try c.decode([String].self, forKey: .twiceOnMac)
        twiceOnRelay = try c.decode([String].self, forKey: .twiceOnRelay)
        chainBreak = try c.decodeIfPresent(String.self, forKey: .chainBreak)
    }

    /// The most ids one acceptance holds: the event is kept forever and its ids come from the
    /// relay (security review, 2026-10-27). More differences than this take another acceptance.
    static let maxCalls = 1000

    /// The first day (UTC) an acceptance can have been recorded: the day the app learned to
    /// record one. The log is read from there, not from its first day.
    static let firstDay = "2026-12-08"

    var count: Int { missingOnMac.count + missingOnRelay.count + twiceOnMac.count + twiceOnRelay.count }

    init(
        missingOnMac: [String] = [], missingOnRelay: [String] = [], twiceOnMac: [String] = [],
        twiceOnRelay: [String] = []
    ) {
        self.missingOnMac = missingOnMac
        self.missingOnRelay = missingOnRelay
        self.twiceOnMac = twiceOnMac
        self.twiceOnRelay = twiceOnRelay
    }

    /// What accepting `c` records: every difference it reported, in its order, up to `maxCalls`,
    /// and only ids of the one allowed shape. Nil when there is nothing to accept.
    init?(accepting c: AuditComparison) {
        var room = Self.maxCalls
        func take(_ ids: [String]) -> [String] {
            let kept = Array(ids.lazy.filter(AuditComparison.isValidCallID).prefix(room))
            room -= kept.count
            return kept
        }
        missingOnMac = take(c.missingOnMac.map(\.callID))
        missingOnRelay = take(c.missingOnRelay.map(\.callID))
        twiceOnMac = take(c.twiceOnMac)
        twiceOnRelay = take(c.twiceOnRelay)
        chainBreak = c.chainBreak.map { AuditComparison.clip($0) }
        guard count > 0 || resetCheckpoint else { return nil }
    }

    /// The event's arguments.
    var arguments: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// An acceptance read back from an event's arguments; nil for anything else, and for an
    /// empty one, one over `maxCalls`, or one with an id of the wrong shape.
    static func decode(_ arguments: String) -> AuditAcceptance? {
        // Each id is at most 69 bytes, plus quotes and a comma.
        guard !arguments.isEmpty, arguments.utf8.count <= maxCalls * 80,
            let a = try? JSONDecoder().decode(AuditAcceptance.self, from: Data(arguments.utf8)),
            a.count > 0 || a.resetCheckpoint, a.count <= maxCalls, (a.chainBreak?.utf8.count ?? 0) <= 256,
            (a.missingOnMac + a.missingOnRelay + a.twiceOnMac + a.twiceOnRelay).allSatisfy(
                AuditComparison.isValidCallID)
        else { return nil }
        return a
    }

    /// The event's text: the ids it accepts, named as the check names them.
    var eventText: String {
        var parts: [String] = []
        if let chainBreak { parts.append("the relay's audit not holding together (\(chainBreak))") }
        if !missingOnMac.isEmpty { parts.append("missing on the Mac: " + AuditComparison.listed(missingOnMac)) }
        if !missingOnRelay.isEmpty { parts.append("missing on the relay: " + AuditComparison.listed(missingOnRelay)) }
        if !twiceOnMac.isEmpty { parts.append("recorded twice on the Mac: " + AuditComparison.listed(twiceOnMac)) }
        if !twiceOnRelay.isEmpty { parts.append("listed twice by the relay: " + AuditComparison.listed(twiceOnRelay)) }
        return "Accepted the differences of the last audit check: " + parts.joined(separator: "; ")
    }

    /// Every acceptance's ids together, for looking up.
    struct Sets {
        var missingOnMac = Set<String>()
        var missingOnRelay = Set<String>()
        var twiceOnMac = Set<String>()
        var twiceOnRelay = Set<String>()

        init(_ all: [AuditAcceptance]) {
            for a in all {
                missingOnMac.formUnion(a.missingOnMac)
                missingOnRelay.formUnion(a.missingOnRelay)
                twiceOnMac.formUnion(a.twiceOnMac)
                twiceOnRelay.formUnion(a.twiceOnRelay)
            }
        }
    }
}

/// Calls whose id isn't the one shape FR-632 allows are refused before they run: the id is the
/// key the audit comparison matches on, so it's checked rather than cut (security review,
/// 2026-10-27).
enum CallCheck {
    static func refusal(callID: String) -> ToolResult? {
        AuditComparison.isValidCallID(callID)
            ? nil
            : .text(
                "Latchkey refused this call: the relay gave it an id of the wrong form. Nothing was done.",
                isError: true)
    }
}

/// The Mac's record of a checkpoint the relay saved (FR-634b): the relay row this check verified,
/// with the relay's clock when it saved it, and the Mac's own newest entry it sent. Recorded as an
/// audit event whose arguments are this as JSON, in the chained log like an acceptance; the next
/// check reads the newest one back and goes on from it (FR-634d, FR-634e).
struct AuditCheckpointRecord: Codable, Equatable, Sendable {
    var head: AuditChain.Head
    var macSeq: Int64

    enum CodingKeys: String, CodingKey { case head = "checkpoint", macSeq = "mac_seq" }

    init(relay: AuditChain.Head, saved: AuditCheckpointSaved, macSeq: Int64) {
        head = AuditChain.Head(seq: relay.seq, hash: relay.hash, time: saved.relayTime)
        self.macSeq = macSeq
    }

    /// The event's arguments.
    var arguments: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// A record read back from an event's arguments; nil for anything else.
    static func decode(_ arguments: String) -> AuditCheckpointRecord? {
        guard arguments.utf8.count <= 512,
            let r = try? JSONDecoder().decode(AuditCheckpointRecord.self, from: Data(arguments.utf8)),
            r.head.seq > 0, let h = Data(hex: r.head.hash), h.count == 32
        else { return nil }
        return r
    }

    /// How far apart the clocks may be before the event names it (FR-634c).
    static let clockSlack: TimeInterval = 60

    /// The event's words, naming the clocks when the Mac's is over a minute from the relay's.
    func eventText(now: Date) -> String {
        var text = "Audit checkpoint saved: relay row \(head.seq), this Mac's entry \(macSeq)"
        let relay = Date(timeIntervalSince1970: Double(head.time) / 1000)
        let skew = now.timeIntervalSince(relay)
        if abs(skew) > Self.clockSlack {
            text += "; this Mac's clock is \(Self.roughly(abs(skew))) \(skew > 0 ? "ahead of" : "behind") the relay's"
        }
        return text
    }

    private static func roughly(_ t: TimeInterval) -> String {
        let (n, unit): (Int, String) =
            t < 3600 ? (Int(t / 60), "minute") : t < 86400 ? (Int(t / 3600), "hour") : (Int(t / 86400), "day")
        return n == 1 ? "1 \(unit)" : "\(n) \(unit)s"
    }

    /// How far before the last checkpoint a check compares from: more than a call's longest run
    /// (200 seconds), so every call chained after it is in the window (agent-protocol.md,
    /// "Checkpoints").
    static let slack: TimeInterval = 600

    /// Where a check from the last checkpoint compares from; nil without one (everything).
    static func windowStart(_ head: AuditChain.Head?) -> Date? {
        head.map { Date(timeIntervalSince1970: Double($0.time) / 1000).addingTimeInterval(-slack) }
    }

    /// The `since` the relay's pages are asked from: `slack` before the window, so a relay row
    /// timed a moment before a call the Mac logged inside it is there too; 0 without a checkpoint.
    static func since(_ head: AuditChain.Head?) -> Int64 {
        guard let start = windowStart(head) else { return 0 }
        return max(0, Int64((start.addingTimeInterval(-slack).timeIntervalSince1970 * 1000).rounded()))
    }

    /// The calls a check compares: from `from` on, and a relay row from before it only when the
    /// Mac logged that call inside the window. Everything when `from` is nil.
    static func window(relay: [AuditEntry], mac: [MacCall], from: Date?) -> (relay: [AuditEntry], mac: [MacCall]) {
        guard let from else { return (relay, mac) }
        let macIn = mac.filter { $0.at >= from }
        let logged = Set(macIn.map(\.callID))
        return (relay.filter { $0.date >= from || logged.contains($0.callID) }, macIn)
    }

    /// Why the relay's witness doesn't hold together with this Mac's record of the last
    /// checkpoint (FR-634d); nil when it does, or when the Mac has no record. `macEntry` gives
    /// the checksum of the Mac's own entry with a number, nil when the log has none.
    static func witnessProblem(
        record: AuditChain.Head?, witness: AuditWitness?, macEntry: (Int64) -> Data?
    ) -> String? {
        guard let record else { return nil }
        guard let witness else { return "the relay has no record of the last checkpoint" }
        guard witness.relaySeq == record.seq, witness.relayHash == record.hash else {
            return "the relay's record of the last checkpoint isn't this Mac's"
        }
        if witness.agentSeq > 0, macEntry(witness.agentSeq)?.hex != witness.agentHash {
            return "this Mac's log no longer has entry \(witness.agentSeq) as the relay saw it"
        }
        return nil
    }
}
