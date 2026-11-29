# 0188. Decision log: easy relay setup

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-10-31 to 2026-10-31 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
easy relay setup, whose current behavior is in [the easy-relay-setup requirements](../requirements/easy-relay-setup.md). Each row keeps its alias `DL-NNN`, its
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
| DL-185 | 2026-10-31 | Easy relay setup for non-technical people: Claude Code sets the relay up and guides them, on free hosting where possible (Google Cloud, AWS, or similar); a personal relay needs no email server (setup code for the first sign-up, email optional); relay images on ghcr.io (as decided 2026-10-20); Apple Developer Program later | spec 009 to come |
| DL-186 | 2026-10-31 | Easy relay setup has two tiers: one default path that works end to end with minimal hassle for non-technical people, and every choice customizable for technical ones (own VPS, domain, Railway, email server); Podman runs and updates the relay on a server | spec 009 FR-901, FR-909, FR-913 |
| DL-187 | 2026-10-31 | Spec 009 build: relay images built and pushed to ghcr.io with every deploy; the guide tested in a new project in the maintainer's Google account; order relay, then guide, then app | spec 009 plan D6, D8 |
| DL-189 | 2026-10-31 | A personal relay without email: a lost passkey is replaced through Claude Code, which (signed in to the host) gives the relay a one-time recovery code; the same account, pairing, and records stay | spec 009 FR-914 |
| DL-190 | 2026-10-31 | The default host for easy relay setup is Google Cloud's free server (e2-micro, US regions), not Oracle; Claude Code installs Google's command-line tool itself; other hosts are the technical operator's choice | spec 009 FR-904 |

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
