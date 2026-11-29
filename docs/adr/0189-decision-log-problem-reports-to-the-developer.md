# 0189. Decision log: problem reports to the developer

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-11-23 to 2026-11-26 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
problem reports to the developer, whose current behavior is in [the feedback-intake requirements](../requirements/feedback-intake.md). Each row keeps its alias `DL-NNN`, its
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
| DL-360 | 2026-11-23 | Problem reports go, only for users who opt in (Off by default), from their relay encrypted to the developer's key, to an intake the developer runs (a small VM, Docker, Go and SQLite); nothing is kept on the user's side, and reports stay at the intake until the developer's agent dispositions them; the developer has no access to any relay. Encryption with Go's standard `crypto/hpke`. What goes in a report is the user's Claude's judgment; the relay changes nothing. Spec draft under review | ("let's go with 2"; "I only own the dev agent"; "why are they retained for the user at all?"; "for golang, I'm sure there's a ready solution"), spec 014 |
| DL-361 | 2026-11-23 | Every relay, self-hosted too, forwards its users' shared reports to Latchkey's developer by default (the user's opt-in decides); an operator can add a block on top. Latchkey's intake answers at a name of its own on the developer's server; the hosted relay moves to a hard-to-guess name | spec 014 FR-1415, FR-1415a, FR-1426 |
| DL-363 | 2026-11-23 | A report is deleted from the intake once the developer's agent dispositions it; nothing is kept there, the repository's history is the record | ("Just delete it. Git is the history"), spec 014 FR-1424 |
| DL-364 | 2026-11-23 | The feedback intake answers at `latchkey-feedback.melisma.net`, on the developer's own server (run outside this repository), with an ordinary certificate; the hosted relay keeps its name (moving it to a hard-to-guess name was weighed and dropped: a stored DNS token for a wildcard certificate and one hard switch, for a small gain). Supersedes the name part of the row above | ("let's get a new hostname for the feedback. something specific to latchkey"), spec 014 FR-1426 |
| DL-366 | 2026-11-23 | Spec 014 as built: the intake and the developer's command live in the relay's Go module (`relay/reports`, `relay/internal/intake`, `relay/cmd/latchkey-intake`, `relay/cmd/latchkey-reports`), published as `ghcr.io/tonimelisma/latchkey-intake`; the relay's settings `REPORTS_INTAKE_URL`, `REPORTS_DEVELOPER_KEY`, `REPORTS_BLOCK`; the developer's private key in the maintainer's personal cloud environment | spec 014 research.md (layout decided by Claude, decided: "layout don't ask me"), plan.md |
| DL-373 | 2026-11-24 | A problem report lists the machines involved: the `feedback` tool asks Claude to name every machine the problem involved (`machines`), and the report carries each one's kind, Latchkey and system versions and screen state, never its name; with none named, every machine online at the time (report format 2) | ("Every online machine"; "make claude also name the machines involved in the feedback specifically"), spec 014 FR-1410, FR-1410a, FR-1412 |
| DL-377 | 2026-11-24 | A problem report holds the id the `feedback` tool gave Claude (fb_…), so the user's chat and the developer's list name the same report | ("Carry Claude's id inside"), spec 014 FR-1412a |
| DL-393 | 2026-11-25 | A problem report carries everything for the chat that filed it: every tool call with its full arguments and answer, Latchkey's logs for the time span (the relay's and each involved machine's), and each page the chat used (address, source with field values blanked, requests, errors, cookie names, whether it was drawing, a screenshot in Latchkey's own browser); passwords and codes always blanked, cookie values never collected | ("Everything for that chat"), spec 014 FR-1440 to FR-1448 |
| DL-394 | 2026-11-25 | Same reports for every account; the sharing setting says plainly that reports include the chat's tool calls, answers, logs and pages | ("Same for everyone, said plainly"), spec 014 FR-1454 |
| DL-395 | 2026-11-25 | Latchkey's own browser always keeps a record of each page (the last 300 events), in memory only, never on disk, gone when the page closes, sent only in a report; Claude's Safari tabs are only read at the report, never changed | ("Always record, memory only"), spec 014 FR-1446, FR-1447 |
| DL-396 | 2026-11-25 | A report may be up to 5 MB, screenshots included, oldest calls left out first; the intake takes 5 MB with byte limits per sender and in all | ("5 MB, screenshots included"), spec 014 FR-1450, FR-1455, FR-1456 |
| DL-397 | 2026-11-25 | The page record runs in a script world of Latchkey's own that the page can't see; no page function is replaced (so no console lines and no method for scripted requests) | ("Hidden world"), spec 014 FR-1446 |
| DL-422 | 2026-11-26 | Cloud sessions run in one shared claude.ai environment whose only variable is `MELISMA_SECRETS_CLIENT_SECRET` (Entra app: all of the dev vault, only `latchkey-reports-private-key` in the release vault); the session-start hook fetches `LATCHKEY_REPORTS_KEY` and `LATCHKEY_INTAKE_TOKEN` from Key Vault into `CLAUDE_ENV_FILE` (supersedes the private key as a variable of the maintainer's personal cloud environment of 2026-11-23 and the intake token as a network secret) | (maintainer's decision), `docs/cloud-sessions.md`, spec 014 plan D5 |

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
