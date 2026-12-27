# 0240. A call right after the relay starts waits for its machine

- Status: accepted
- Date: 2026-12-10

## Context and problem

Every relay release restarts the relay. Its machines reconnect by themselves, but until each has,
a call to it was answered "offline" at once. On 2026-12-10 a restart took 68 seconds and the Mac
came back 38 seconds later, because by then it waited 30 seconds between attempts. Calls made in
that time failed.

Requirements: FR-004a, FR-014b ([requirements/core.md](../requirements/core.md)).

## Decision drivers

- A restart nobody asked for shouldn't fail Claude's work.
- Fail fast, never hang (Constitution II): every wait has a limit, and a machine that is really
  away is still answered at once.
- No queue (FR-025): a call is never delivered after its caller has stopped waiting.

## Considered options

### Wait up to 20 seconds, only after a start and only for a machine that was just connected (chosen)

- Good: the relay knows which machines the restart cut off: they were seen shortly before it and
  said no goodbye. Everyone else is answered at once, as before.
- Bad: for 2 minutes after a start, a machine that went away in the same minutes costs a call 20
  seconds before the same answer.

### Wait for any machine whose connection just ended

- Good: covers a machine's own network drops too.
- Bad: those last unpredictably long, so most such calls would wait for nothing.

### Two relays during an update, the new one taking over

- Bad: one SQLite file and connections held in memory; far more machinery than the problem.

## Decision

- `hub.Config.RejoinWindow` (2 minutes) and `RejoinWait` (20 seconds). A caller that stops waiting
  ends the wait. The call's own deadline starts when the machine is there.
- Choosing a machine for a call that names none counts one that is about to reconnect as online, so
  the call never runs on another machine only because that one came back first.
- Machines wait at most 10 seconds between attempts (was 30 on a Mac, 60 on Linux). With the
  relay's limit of one connection per address every 2 seconds, that is far from it.
- The relay's start line says how long each step of starting took, so the next long restart shows
  where the time went.

## Confirmation

`relay/internal/hub/rejoin_test.go`, `TestChooseMachine` (relay/internal/mcpserver),
`ReconnectPolicyTests` (macOS), `TestBackoffDoublesFromOneSecondToTen` (Linux).

## Retirement proof

Retire when a relay update no longer drops its machines' connections.

## Reversal plan

Leave `RejoinWindow` and `RejoinWait` at zero: a call to a machine that isn't connected is answered
at once.
