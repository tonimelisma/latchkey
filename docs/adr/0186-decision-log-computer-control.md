# 0186. Decision log: computer control

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-10-22 to 2026-11-23 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
computer control, whose current behavior is in [the computer-control requirements](../requirements/computer-control.md). Each row keeps its alias `DL-NNN`, its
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
| DL-079 | 2026-10-22 | Computer control is built even though it works only while the screen is on and unlocked; otherwise Claude is told why | spec 006 |
| DL-247 | 2026-11-02 | Computer control gets a background mode: Claude names an app; buttons pressed and keys sent to that app only, a picture of just its window; the pointer only for clicks at a spot | ("Background first"), spec 006 FR-510 |
| DL-263 | 2026-11-03 | An app's window is listed with each element once and repeated label text left out, 300 at a time; Claude continues (`after`), narrows by a word (`match`) or a part (`within`) from the same look; the list says when it was cut | ("Continue, narrow, dedupe"), spec 006 FR-512 |
| DL-264 | 2026-11-03 | Claude can choose a dropdown's option by name in a named app (`choose`): native menus by typing the name, web dropdowns by pressing the option | ("Yes, a choose action"), spec 006 FR-513 |
| DL-265 | 2026-11-03 | Typing into an element of a named app only once its keyboard focus is really there; answers give the value after and name anything else that changed | bug report 2026-11-03, spec 006 FR-511, FR-514 |
| DL-357 | 2026-11-23 | computer_act press on a list or sidebar row (or its cell or text) selects the row through Accessibility, no pointer | ("press selects the row"), spec 006 FR-515; for Finder's sidebar superseded by [ADR 0202](0202-a-press-on-a-row-of-finders-sidebar-also-opens-it.md) (the row is opened too) |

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
