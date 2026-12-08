# 0236. Each machine's audit rows form a hash chain on the relay

- Status: accepted
- Date: 2026-12-08

## Context and problem

The relay's `audit_log` held plain rows: anyone with the database could edit or delete a call's
row, and nothing on either side could show it. The Mac's log is chained (FR-612), but its key
lives on the same Mac. A review of established practice (issue #72) found two gaps:

- the relay's record is not tamper-evident;
- neither side holds evidence about the other's log that its owner can't quietly rewrite.

Sources: CloudTrail log-file validation; Certificate Transparency and C2SP tlog-witness;
Crosby & Wallach 2009; NIST SP 800-53 AU-9(2).

This ADR covers the relay's half. The machines' half (checkpoints both ways) builds on it in a
later increment of issue #72.

Requirements: FR-022c ([requirements/core.md](../requirements/core.md)); FR-022b, FR-630, FR-634.

## Decision drivers

- A row is evidence only once it is final: FR-022b writes it before the call and sets the
  outcome after.
- The machine must be able to check the chain from what an audit page gives it.
- No change to the agent protocol in this increment.
- The smallest correct design.

## Considered options

### A per-machine SHA-256 chain, each row chained when its call ends (chosen)

- Good: a running call's row stays open (`seq` NULL), so in-flight is explicit. Once chained, a
  row never changes, so the chained part is append-only.
- Good: one chain per machine is exactly what that machine can witness.
- Good: the hash covers only fields an audit page carries, so the machine can recompute it.
- Bad: one write lock per finished call, to give out the next place. Calls end one at a time
  per machine, so this costs little.

### Chain at insert time

- Bad: the outcome is set after the row is chained, so the hash would cover a value that then
  changes, or the row would need a second chained row for its outcome.

### Separate intent and outcome rows, each chained

- Bad: "no answer" would need a new outcome value, which installed agents refuse.
- Bad: two rows per call, and every reader of the audit would have to join them.
- Open rows give the same information: a row not yet chained is a call still running, and
  closing it at startup says when the relay stopped knowing.

### Merkle tree or signed tree heads (C2SP signed notes)

- Bad: proofs and signatures are for verifiers who don't hold the log. The only verifier here is
  the machine itself, over its authenticated connection. A plain chain checked from the last
  checkpoint is enough.

## Decision

Migration 17 adds `chain`, `seq` and `hash` to `audit_log`:

- `chain` is the device id, or `user:` and the account's id for a row without a machine.
- `FinishAudit` chains the row in a `BEGIN IMMEDIATE` transaction. `seq` is the chain's last
  plus one; `hash` is `agentproto.AuditHash(previous hash, the row)`.
- A chained row can't be finished again.
- `AddAudit` (calls that reach no machine, the Mac's own removals) starts and finishes at once.
- At startup the hub closes every row not yet chained, oldest first and as it is (`error`),
  and logs how many. This closes calls the last run left running, and at the first start the
  rows from before the chain.

Not built, with reasons (issue #72):

- **A forward-secure key for the Mac's log.** In the next increment the relay holds the Mac's
  chain head, so rewriting entries from before the last checkpoint shows even with the key. A
  key that evolves and is forgotten would also stop the app from checking its own older entries
  (FR-612).
- **Retention by age.** FR-630 keeps the audit until the account is deleted, a decision made
  when the 30-day limit was retired.

## Confirmation

- `TestAuditHashVector` and `TestAuditHashSeparatesFields` (relay/agentproto). The vector was
  checked against an independent implementation.
- `TestAuditChain`, `TestAuditChainPerMachineUnderLoad` and `TestCloseUnfinishedAudits`
  (relay/internal/store).
- `TestStartClosesUnfinishedAudits` (relay/internal/hub).

## Retirement proof

Retire if the audit moves out of SQLite, or if a third party needs to check the relay's log
without the machines (then a signed tree head).

## Reversal plan

Drop the three columns (migration 17's down), and make `FinishAudit` a plain UPDATE again.
