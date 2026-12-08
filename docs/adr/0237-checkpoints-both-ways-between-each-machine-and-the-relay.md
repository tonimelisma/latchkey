# 0237. Checkpoints both ways between each machine and the relay

- Status: accepted
- Date: 2026-12-08

## Context and problem

ADR 0236 chains each machine's rows on the relay. A chain only shows tampering to someone who
remembers an earlier head. The Mac's log is chained too (FR-612), but its key is on the Mac.
The audit check (FR-634) also compared every call since the beginning at every connection, so
its work grew with every call, and a difference it reported never went away.

Issue #72 asked for:

- the machine to witness the relay's log, and the relay the machine's;
- the check to start from the last agreed point;
- the clocks to be compared.

Requirements: FR-634b to FR-634f ([requirements/core.md](../requirements/core.md)); FR-1050
([requirements/multi-host.md](../requirements/multi-host.md)).

## Decision drivers

- Each side holds the other's last head, in a place the other can't rewrite (NIST SP 800-53
  AU-9(2); the C2SP tlog-witness model).
- An agent never takes the relay's word for its own record.
- A difference keeps warning until it is explained or accepted.
- Older agents and older relays: as before, the relay ships first; agents opt in with a feature.

## Considered options

### Checkpoints after a clean check, kept on both sides (chosen)

How it works:

- After a check where everything matched, the agent sends the newest relay row it verified and
  its own newest entry (`audit_checkpoint`).
- The relay keeps the checkpoint only if that row is in the machine's chain, records an event,
  and returns it as `witness` in later pages.
- The agent records the saved checkpoint in its own chained log, then goes on from that record:
  - it checks the chain from it;
  - it holds the witness to it and to its own log;
  - it compares calls from 10 minutes before it.

Good:

- tampering on either side shows at the next check;
- the comparison covers only what is new;
- the relay's event record shows a machine log that went back, and clocks over a minute apart.

Bad:

- A Linux server's log has no chain, so its checkpoints carry no agent part.
- An agent without a record (its first check, or after accepting a break) takes the first row in
  its pages as given (trust on first use).

### Signed checkpoints (C2SP signed notes)

Bad: they serve verifiers who don't hold the log. Here each side checks the other over the
authenticated connection.

### A checkpoint after every check

Bad: the next check starts near the checkpoint, so a difference found before it would stop being
reported. Checkpoints only after clean checks, or after the Owner accepts (FR-638, FR-634f).

### A forward-secure key for the Mac's log (Schneier & Kelsey)

Bad: the relay now holds the Mac's head, so rewriting entries from before the last checkpoint
shows even with the key. Forgetting old keys would also stop the app from checking its own
older entries (FR-612).

## Decision

The first option, with these details:

- **Pages:** from 20 minutes before the last checkpoint. Calls are compared from 10 minutes
  before it, and a relay row from before that is kept only when the machine logged that call
  inside the window.
- **Rewind detection:** a row numbered at or before the checkpoint but started after it means
  the relay's chain went back.
- **Accepting a break:** the Owner can accept a break like a missing call (FR-638). The
  acceptance names the break, and the next check starts again without a record.
- **Clocks:** compared at each checkpoint (FR-634c). The relay names a difference over a minute;
  so does the Mac's event.

## Confirmation

- `TestAuditCheckpoint`, `TestAuditCheckpointNeedsTheFeature` (relay/internal/hub);
  `TestVerifyAuditChain` (relay/agentproto); `TestAuditCheckpoints` (linux/internal/agent).
- `AuditChainTests` and `AuditCheckpointTests` (macos/Tests).

## Retirement proof

Retire when a third party must verify the relay without the machines (then signed tree heads),
or when the audit moves out of the relay.

## Reversal plan

Drop `audit_checkpoint` from the agents' features. The relay then sends no witness and the
agents compare everything again; `audit_checkpoints` can stay or be dropped (migration 18's down).
