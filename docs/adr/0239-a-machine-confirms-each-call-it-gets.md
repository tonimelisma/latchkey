# 0239. A machine confirms each call it gets

- Status: accepted
- Date: 2026-12-10

## Context and problem

The audit check (FR-634) is there to show that a log was tampered with. On 2026-12-09 it warned
of a call missing from the Mac's log when nothing was wrong:

- 20:05:06 UTC: the Mac loses its network and sees its connection end.
- 20:05:26: Claude makes a call. The relay hasn't noticed (it takes up to 45 seconds of silence),
  writes the audit row (FR-022b) and sends the call on the dead connection. The send succeeds: it
  only puts the bytes in a buffer.
- 20:08:24: the Mac connects again. The call is gone for good.

The relay recorded how the wait ended (`error` or `timeout`). The check takes every outcome but
`offline` as a call the machine got, so it warned at every connection. ADR
[0234](0234-the-relay-writes-a-calls-audit-row-before-sending-it.md) had named one case, a relay
stopped between the write and the send, and took it to be a moment; a lost network makes it
most of a minute, and each relay release restarts it.

Requirements: FR-022d ([requirements/core.md](../requirements/core.md)); FR-022b, FR-022c, FR-634.

## Decision drivers

- The check warns only when something is wrong: a warning that comes with every bad network
  trains the Owner to accept differences unread.
- It still warns about a call the machine had and its log lost.
- The audit chain's hash and the database stay as they are.

## Considered options

### The machine confirms each call; an unconfirmed one is `offline` (chosen)

- Good: exact. `offline` already means "never reached the machine" to the database, the chain and
  every installed machine's check, so only the confirmation is new.
- Bad: one small message and one small database write more per call; a new message type, so the
  relay is released before the machines.

### Every call without an answer is `offline`

- Good: only the relay changes.
- Bad: a call that timed out on the machine would never be missed from its log.

### A WebSocket ping after each call

- Good: every installed machine answers one already.
- Bad: the pong comes from the network library, before the app has the call; an app that stops
  in between still leaves a false warning.

### The machine explains it from its own record of when it was connected

- Bad: not complete. A network cut is noticed by neither side for seconds, so a call can be lost
  while both think they are connected.

## Decision

- `received` (agent to relay, with the call's id): the machine has the call and its log will show
  it. The Mac sends it once the call's mark is on disk (FR-667), before the call runs. A Linux
  server keeps no mark, so it sends `received` first and doesn't run a call it can't confirm:
  a command that kills the program is then in the relay's audit as one that got there.
- The relay writes a call's row as `offline`, makes it `error` at `received`, and sets the rest
  from the answer. A wait that ends without an answer or a `received` ends as `offline`, and so
  does a row the relay's stop left unfinished.
- A call Claude's app cancels isn't settled at once: the relay tells the machine, then waits for
  `received` up to the call's deadline. Otherwise cancelling at once would hide a call that ran.
- What Claude is told doesn't change: a call that timed out may still arrive late and run.
- A machine that doesn't announce `received` is taken to have a call once it is sent, as before.

## Confirmation

`TestACallTheMachineNeverGotIsOffline`, `TestACallTheMachineConfirmedIsExpectedInItsLog` and
`TestCancellingACallDoesNotHideIt` (relay/internal/mcpserver), `TestAuditReceived` (relay/internal/store),
`TestReceivedIsFreeOncePerCall` (relay/internal/hub).

## Retirement proof

Retire when calls reach a machine over something that reports delivery itself.

## Reversal plan

Drop `received` from the agents' features: the relay then takes a sent call as one the machine
has, as before.
