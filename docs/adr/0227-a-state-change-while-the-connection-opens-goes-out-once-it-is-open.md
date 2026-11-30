# 0227. A state change while the connection opens goes out once it is open

- Status: accepted
- Date: 2026-11-30

## Context and problem

The Mac reports its state at once on every change (FR-036). `RelayConnection.sendState` sends
only on an open connection, and the connection opens when the relay's `welcome` arrives, after
the hello (which carries the state) was made. A change in that gap was reported to no
connection and dropped; the relay heard of it only with the next heartbeat, 15 s later by
default. Issue [#44](https://github.com/tonimelisma/latchkey/issues/44):
`aChangeGoesOutAtOnce` waited only for the relay to note the hello and failed on a busy Mac
runner whose welcome came later than the test's change. Nothing may be sent before the welcome
(a state frame sent during the handshake was refused with 4005).

## Decision drivers

- FR-036: a change goes out at once, whatever the connection was doing.
- FR-036a: no extra frames; an unchanged state isn't sent again.
- One owner: `StateFrames` decides what goes out.

## Considered options

### Once open, report the state if it differs from the hello's (chosen)

- Good: one check per connection; `StateFrames` starts from the hello's state, so an
  unchanged state is skipped and a change is sent at once. No queue, nothing sent early.
- Bad: reads the state once more per connection (cheap; it is read for every heartbeat).

### Keep the change that found no connection and send it on open

- Bad: a second place that knows "a change is pending"; and the state read on open is the
  newer one anyway.

### Make the test wait for the welcome only

- Bad: the change the test made in the gap is a real one Latchkey loses; only the test would
  stop seeing it.

## Decision

`handshake` returns the state its hello carried; `StateFrames.connected(hello:)` starts the
connection from it, and `run` calls `sendState()` once the connection is open.

## Consequences

- FR-036b; `aChangeWhileTheConnectionOpensGoesOutOnceItIsOpen` changes the state during the
  handshake and sees it reach the relay without a heartbeat.
- `aChangeGoesOutAtOnce` waits for the connection to be open before its change.
