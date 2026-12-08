# 0234. The relay writes a call's audit row before sending it, and names a rejected token

- Status: accepted
- Date: 2026-12-08

## Context and problem

The hosted relay was stopped for 15 hours on 2026-12-07. Two problems showed afterwards.

The Mac's audit check (FR-634) had reported for two weeks that three calls were missing on the
relay: two `shell_run` and one `shell_check`, each in the Mac's log and not in the relay's
`audit_log`. Each happened while the relay shut down for an update or lost the Mac's connection
mid-call. The relay wrote a call's row only when the call returned, so a process that stopped
before then lost the row, though the Mac had run the call. The check warns at every connection
and can never clear, since both logs are append-only (FR-022, FR-612).

After the restart, Claude's connector kept sending its expired access token and never asked for
a new one, though its refresh token was valid for 90 more days: all 9 refreshes Claude tried
during the outage had failed at the proxy with 502. The relay's 401 carried the same challenge
as for a request with no token, without `error="invalid_token"`.

Requirements: FR-022b, FR-040a ([requirements/core.md](../requirements/core.md)); FR-022, FR-632,
FR-634.

## Decision drivers

- An audit trail is complete only if every action is recorded before it takes effect
  (write-ahead), not after it succeeds.
- No change to the agent protocol: Macs and Linux servers already installed keep working.
- Standards over guesses about one client: RFC 6750 says what a rejected token's 401 carries.

## Considered options

### Write the row first, as an error, and update it at the answer (chosen)

- Good: no call reaches a machine without a row; a row the relay never finishes says `error`,
  which is what Claude got; no new outcome, so the protocol and both agents are unchanged.
- Bad: a relay stopped between the write and sending the call leaves an `error` row for a call
  the machine never got, which the Mac's check reports as missing on the Mac. The window is a
  single in-memory send, against minutes for a shell call.

### A new outcome `unfinished`

- Bad: the agents parse the outcome; installed ones would call the audit malformed. A schema
  migration of `audit_log`'s CHECK constraint as well.

### Write after the answer, but flush open calls at shutdown

- Bad: a crash, an out-of-memory kill or a lost container still loses them.

## Decision

`forward` calls `StartAudit` (outcome `error`, duration 0) before the hub sends the call, and
`FinishAudit` with the outcome and duration after it returns; if the first write failed, the
second adds the row as before. Calls that reach no machine are written once, as before.

A 401 to a request that sent a bearer token carries `error="invalid_token"` before
`resource_metadata`; a 401 without a token and every 403 keep the plain challenge.

The three old discrepancies are history the check can't explain: on the maintainer's Mac and its
relay account, both logs for that Mac were cleared together on 2026-12-08, at the maintainer's
word, so the check starts clean.

## Confirmation

`TestAuditRowIsWrittenBeforeTheCallIsSent` (relay/internal/mcpserver) and
`TestRejectedTokenChallenge` (relay/internal/oauth).

## Retirement proof

Retire when the agent protocol gains a way to say a call's end is unknown, or when audit rows
are written by something that outlives the relay's process.

## Reversal plan

Replace the `auditStart`/`auditFinish` pair in `forward` with the single `audit` call after the
answer; the challenge is one string in `Protect`.
