import Foundation

/// Decides when a change of the Mac's state goes to the relay, so a burst of changes (a charger
/// flapping, a storm of power notifications) can't flood it: an unchanged state isn't sent again,
/// and changes go out at most once per `minInterval`, the last one after the wait. Heartbeats
/// are sent regardless (agent-protocol.md "state").
struct StateFrames {
    static let minInterval: Duration = .seconds(1)

    enum Decision: Equatable {
        case send
        case skip
        case later(Duration)
    }

    /// The state the relay has, and when it was sent as a state frame (nil: it came in a hello).
    private var last: (state: AgentState, at: ContinuousClock.Instant?)?

    func decide(_ state: AgentState, at now: ContinuousClock.Instant) -> Decision {
        guard let last else { return .send }
        var same = state
        same.observedAt = last.state.observedAt  // when it was read is not a change
        same.health = last.state.health  // always changing: it goes with the heartbeat (FR-065b)
        if same == last.state { return .skip }
        guard let at = last.at else { return .send }
        let wait = Self.minInterval - (now - at)
        return wait > .zero ? .later(wait) : .send
    }

    mutating func sent(_ state: AgentState, at now: ContinuousClock.Instant) { last = (state, now) }

    /// A new connection starts fresh with the state its hello carried: that state isn't sent
    /// again, and a change from it goes out at once.
    mutating func connected(hello state: AgentState) { last = (state, nil) }
}
