# 0194. Decision log: shell

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-10-22 to 2026-11-21 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
shell, whose current behavior is in [the shell requirements](../requirements/shell.md). Each row keeps its alias `DL-NNN`, its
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
| DL-082 | 2026-10-22 | Shell has full sessions: start, check later, send input, stop | spec 004 |
| DL-121 | 2026-10-25 | At most 32 shell commands run at once; state reports are at most one a second on change | spec 004 FR-312, spec 001 FR-036a |
| DL-174 | 2026-10-27 | Nothing left behind: a Shell command's leftover processes are stopped when it finishes (followed while it runs, even after leaving its terminal) unless Claude asked to keep them for a lease (default 0 minutes, renewed by checking the job, at most 24 hours after it finished); each command gets a scratch folder; writes outside scratch, the command's own folder, Downloads, package caches, and what Claude declared fail, and Claude retries; shell startup files, launch agents, and login items only when declared; what is left goes on a Left Behind list in the Activity window and to Claude in the answer; the Owner is notified only of leftovers nobody meant to leave; whatever Latchkey removes goes to the Trash | spec 004 FR-313 to FR-326, spec 001 FR-640 to FR-643 |
| DL-175 | 2026-10-28 | `~/.ssh` and every project's git hooks join the places a Shell command may write only when it declares them; work handed to other programs (`open`, `osascript`, `launchctl`) stays allowed, a documented gap | spec 004 FR-319 |
| DL-178 | 2026-10-28 | A Shell command opens apps, files, or links through macOS and scripts other apps only when declared in `uses` (`open`, `app_scripts`); changes settings only with the domain's file in `~/Library/Preferences` declared in `writes` (never Latchkey's own); a quick double fork is stopped with the rest (supersedes the gap in the row above) | spec 004 FR-327 to FR-329 |
| DL-217 | 2026-10-29 | Shell never scripts other apps (`osascript` always refused, `app_scripts` withdrawn): a script would have to run outside the fence and could run anything; Claude uses Latchkey's own tools | spec 004 FR-328 |
| DL-221 | 2026-10-29 | Shell's self-check: when broken, keep running and warn (not refuse commands) | spec 004 FR-330 |
| DL-222 | 2026-10-29 | Shell checks its fence and mark at start; when broken, it keeps running, warns Claude in every answer, and notifies the maintainer once | spec 004 FR-330 |
| DL-244 | 2026-11-02 | What Claude's shell commands open through macOS opens behind the Owner's app (`open -g`); `/usr/bin/open` for the front | ("Background"), spec 004 FR-331 |
| DL-266 | 2026-11-03 | Shell tells Claude when macOS stopped a program a command started (from macOS's crash reports); zsh here-documents work in the fence | bug report 2026-11-03, spec 004 FR-332, plan |
| DL-320 | 2026-11-21 | A command's scratch folder of 100 MB or more is deleted outright, not moved to the Trash (smaller ones still go to the Trash) | ("Delete big ones outright", after build folders in the Trash, 9.8 GB, filled the Mac's disk), spec 004 FR-316 |
| DL-340 | 2026-11-21 | Builds work in Shell: `xcodebuild` and `swift` (also from `make` and scripts) run with their own sandboxes off, since macOS can't start one inside Latchkey's fence; the fence still applies; an answer says when a program tried a sandbox of its own | ("fix and test"), spec 004 FR-333, FR-334 |
| DL-341 | 2026-11-21 | Shell builds also turn off Xcode's task sandbox, and each command gets Xcode's asset-catalog daemon to itself, so a fenced daemon left by one build never breaks another build, Latchkey's or the Owner's own Xcode | ("fix and test"), spec 004 FR-333 |
| DL-343 | 2026-11-21 | Xcode tests in Shell: with `open` declared, the build stays inside the fence and only the test step (`xcodebuild test-without-building`) runs outside, through `LatchkeyXcodeTests` in Latchkey's app, which runs nothing else and which commands can't change; without `open`, tests are refused at once with how to declare it | ("Test step outside fence"), spec 004 FR-335, plan "Tests" |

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
