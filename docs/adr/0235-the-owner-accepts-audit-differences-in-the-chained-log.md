# 0235. The Owner accepts audit differences with an entry in the chained log

- Status: accepted
- Date: 2026-12-08

## Context and problem

The Mac compares its activity log with the relay's audit of this Mac after each connection
(FR-634). A call on one side only (missing on the Mac or on the relay), or an id recorded or listed
twice, is reported at every check for good: both logs are append-only (FR-022, FR-612, FR-636),
so nothing the check reported can ever go away. On 2026-12-08 three such calls, whose cause was
fixed in ADR 0234, could be cleared only by wiping both logs for that Mac. A check that warns
forever about a difference already understood trains the Owner to ignore the warning, and a new
difference is then lost among the old ones.

Requirements: FR-638, FR-639 ([requirements/core.md](../requirements/core.md)); FR-612, FR-633,
FR-634. Tracking issue #72, decision 1.

## Decision drivers

- Never delete or edit an audit entry (FR-636; NIST SP 800-53 AU-9).
- The way to stop a warning must itself be on record and tamper-evident.
- A new difference must still warn.
- Ids come from the relay, so anything kept from them is checked and bounded (the security
  review's bounds in `macos/App/Audit.swift`).

## Considered options

### An acceptance entry in the Mac's chained log (chosen)

- Good: nothing is removed; the acceptance is one more chained, sealed event of the app's own
  (FR-633), so it is as tamper-evident as every other entry, shown in the Activity window and
  exported. Each accepted id is tied to its kind and side, so the same id turning up as a
  different difference still warns, and one that appears on its missing side simply matches.
- Bad: every check reads the acceptance events back (decrypting the events of the days since the
  feature exists); an acceptance under a log key that is gone can't be read, and its differences
  warn again.

### Wipe both logs for the Mac (what happened on 2026-12-08)

- Bad: destroys the whole history on both sides to clear a few calls; needs the operator's hands
  on the relay's database; leaves no record of why the history ends.

### Keep the accepted ids in user defaults or a separate file

- Bad: outside the chain, so anyone who can write the user's files could silence the check
  without a trace.

### Accept automatically after some time

- Bad: a real loss would silence itself; only the Owner knows whether a difference is understood.

## Decision

When the last check reported differences, the Activity window shows Accept Differences… beside the
warning. It asks for confirmation that says what accepting does: later checks stop warning about
these differences, new ones still warn, and nothing in either log is deleted or changed. On
confirmation the app records an `audit` event whose text names the ids and whose sealed
`arguments` are `{"missing_on_mac": [...], "missing_on_relay": [...], "twice_on_mac": [...],
"twice_on_relay": [...]}`; the event's time is when. One acceptance holds at most 1,000 ids, each
of the form FR-632 allows; more differences take another acceptance. Every comparison reads the
acceptances back (from 2026-12-08 on) and counts a difference of the accepted kind and side as
"accepted earlier left out", as it counts the other left-out calls.

## Confirmation

`AuditTrailTests` in `macos/Tests/AuditTrailTests.swift`: `acceptingTakesWhatTheCheckReported`,
`acceptedCallsAreLeftOutAndCounted`, `aNewDifferenceStillWarns`, `anAcceptanceIsBounded`,
`theWindowSaysWhatAcceptingMeans`, `theAcceptanceIsAChainedEventReadBack`.

## Retirement proof

Retire when the comparison runs from mutual checkpoints (issue #72, decision 4) in a way that
lets a difference before the last checkpoint be settled there instead.

## Reversal plan

Remove the button and the `accepted` parameter of `AuditComparison.compare`; the recorded
acceptance events stay in the log as ordinary audit events.
