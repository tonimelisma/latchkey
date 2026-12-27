# 0185. Decision log: the Claude plugin (withdrawn)

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-11-01 to 2026-11-01 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
the Claude plugin (withdrawn), whose current behavior is in [the claude-plugin requirements](../requirements/claude-plugin.md). Each row keeps its alias `DL-NNN`, its
position in the log, and the date it was decided; code and docs that cited "decisions.md,
<date>" find the row here by its date.

## Decision drivers

- Every decision in one place, an ADR, with nothing lost from the log.
- The behavior each decision produced is stated in the requirements; these rows say when and why.

## Considered options

### One ADR per area, the rows unchanged

- Good: nothing reworded or lost; a reader finds an area's history in one file.
- Bad: an entry is a row, not a full MADR record.
- Failure modes: none for running code; a row whose "Where" names a file that later moved still
  names its old place.

### One ADR per row

- Good: one decision per file.
- Bad: about 425 files of one sentence each, most restating a requirement.
- Failure modes: the index becomes unreadable.

## Decision

One ADR per area, the rows unchanged, in the log's order:

| Alias | Date | Decision | Where |
|---|---|---|---|
| DL-211 | 2026-11-01 | Plugin choices approved: skills only, no connector or relay address (a hosted-relay variant waits for the directory listing); catalog at the repository root, plugin in `plugin/` with its own checks; two skills, `latchkey` and `set-up-latchkey`; the relay guide moved into the setup skill, no copy at the old path; plugin version raised with every change, enforced by a check; a plugin line on the relay's account page and a README step; each plugin release measured with real Claude (Sonnet) with and without the plugin on pretend tools | spec 011 plan "Choices made for the maintainer" |

## Consequences

New decisions get their own ADR; these tables take no new rows. A row replaced later says so in
its own text or in the ADR that replaced it.

## Confirmation

`script/process-check` checks the rows' cited paths and links with every other doc; the
requirements each row names carry their own tests.

## Retirement proof

None needed: this is the record. A row is retired by a new ADR that says it replaces `DL-NNN`.

## Reversal plan

None: the record stays.
