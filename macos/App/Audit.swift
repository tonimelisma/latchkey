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
    case entries([AuditEntry])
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
        limit: Int = pageSize, maxEntries: Int = maxEntries, _ page: @Sendable (Int64) async -> AuditPage?
    ) async -> AuditFetch {
        var all: [AuditEntry] = []
        var since: Int64 = 0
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
            guard let next = answer.nextSince else { return .entries(all) }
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
    /// Calls the relay sent to the Mac (any outcome but `offline`) that aren't in the Mac's log.
    var missingOnMac: [AuditEntry] = []
    /// Calls in the Mac's log that aren't in the relay's audit.
    var missingOnRelay: [MacCall] = []
    /// Left out and counted: calls from before call ids (the relay's rows with no id, the Mac's
    /// actions without one or with an id of the older per-connection kind such as "c_1").
    var beforeCallIDs = 0
    /// Left out and counted: the Mac's calls through an earlier pairing (another device ID, so
    /// in another device's audit on the relay).
    var otherPairings = 0
    /// Left out and counted: calls on one side only that are recent enough to be still running.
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

    var allMatch: Bool { missingOnMac.isEmpty && missingOnRelay.isEmpty && twiceOnMac.isEmpty && twiceOnRelay.isEmpty }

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
    static func compare(
        relay: [AuditEntry], mac: [MacCall], macWithoutIDs: Int, device: String, now: Date,
        grace: TimeInterval = AuditComparison.grace, switchOver: Date = AuditComparison.callIDSwitchOver,
        oldQuits: [Date] = [], accepted: [AuditAcceptance] = []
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
            } else if r.date > recent {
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

    /// A relay-supplied value (call id, tool, Claude app name) cut to 64 characters.
    /// Bounded in Unicode scalars and bytes, not characters: one character can carry thousands of
    /// combining marks (security review, 2026-10-27). At most 64 scalars and 256 bytes.
    static func clip(_ s: String) -> String {
        guard s.unicodeScalars.count > 64 || s.utf8.count > 256 else { return s }
        var kept = String.UnicodeScalarView()
        var bytes = 0
        for scalar in s.unicodeScalars {
            let size = String(scalar).utf8.count
            guard kept.count < 63, bytes + size <= 253 else { break }  // room for "…" (3 bytes)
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
        let calls = matched == 1 ? "1 call matches" : "\(matched) calls match"
        parts.append(allMatch ? "all \(calls)" : calls)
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

    enum CodingKeys: String, CodingKey {
        case missingOnMac = "missing_on_mac", missingOnRelay = "missing_on_relay", twiceOnMac = "twice_on_mac"
        case twiceOnRelay = "twice_on_relay"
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
        guard count > 0 else { return nil }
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
            a.count > 0, a.count <= maxCalls,
            (a.missingOnMac + a.missingOnRelay + a.twiceOnMac + a.twiceOnRelay).allSatisfy(
                AuditComparison.isValidCallID)
        else { return nil }
        return a
    }

    /// The event's text: the ids it accepts, named as the check names them.
    var eventText: String {
        var parts: [String] = []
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
