# 0199. Decision log: CI, branches and releases

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-10-24 to 2026-11-26 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
cI, branches and releases. Each row keeps its alias `DL-NNN`, its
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
| DL-090 | 2026-10-24 | Worktrees are removed as soon as their work is on main, with no day's wait: sessions leave with ExitWorktree remove, helper agents' worktrees go when merged, and tidy (after every push and at session start) removes any merged, clean worktree no live session holds; only a copy with no commits of its own waits an hour | CLAUDE.md Git |
| DL-098 | 2026-10-24 | All work ends every turn on main and pushed (unfinished work pushed to its branch); no stashes; leftovers from earlier sessions, Dependabot's included, are integrated without asking; hooks check for loose ends at session start and before every turn ends and refuse git commands that can lose work | CLAUDE.md Nothing left behind |
| DL-212 | 2026-11-01 | The README is a short product page (promise, a picture of a phone chat, five steps including the relay and macOS's permissions, what you can ask, you stay in charge, links); the details moved to docs/how-it-works.md and docs/development.md; until there is a download, it asks people to watch for releases | maintainer |
| DL-272 | 2026-11-04 | Releases are tags on commits on main (`v<x.y.z>` Mac app, `server-v<x.y.z>` Linux), given at install or release time as the highest tag + 1; GitHub refuses a taken tag, so parallel sessions never share a number; no version is written in files (`project.yml` says 0.0.0 for Debug builds, linux/VERSION removed) | ("releases … based on commits, and tag a commit … so git takes care of concurrency"), `scripts/release-tag.sh`, CLAUDE.md "Every increment ships" |
| DL-292 | 2026-11-07 | Latchkey never disturbs the user while the Mac is unlocked: nothing comes to the front, no app the user may be using is driven, no pointer or keystrokes; exceptions computer control, acting in the user's Safari tabs, the shell's open. Removed: all of Mail (better done through mail providers' APIs), WhatsApp sending and WhatsApp Web (unreliable), Notes' window editing, Messages' window actions, Reminders' flag/tag/subtask/section setters. README explains what works when | Constitution IV; specs 002, 007, 008, 012 |
| DL-348 | 2026-11-23 | The Mac updates itself: a per-user launchd agent (`macos/scripts/auto-update.sh`, set up by `updater-setup.sh` with every install) installs the newest CI-made `mac-<x.y.z>` tag on main from its own clone, with the install's idle wait and checks, outside Latchkey's process tree; a request file starts it now (`install-now` skips the idle wait, only when the maintainer says so); `install.sh` installs only CI's newest tag | (2026-11-23: "the owner's Mac should auto-update Latchkey the same way"), docs/cloud-sessions.md |
| DL-349 | 2026-11-23 | Live checks run in a fresh cloud session from claude.ai with its own Latchkey tools (`state-check.sh prompt`, `record`, `merge`), the Mac's screen state and focus watcher read through `shell_run`; merging goes through pull requests merged by rebase | Decided 2026-11-23, docs/cloud-sessions.md "Live checks", CLAUDE.md "Git and worktrees" |
| DL-359 | 2026-11-23 | The whole Mac unit test suite also runs in mac-build.yml on GitHub's macOS runner, reported and not a gate (the runner misses about 30 timing limits on main too), so cloud sessions test Mac changes without the owner's Mac | (2026-11-23: no more Latchkey approvals; "fix all the issues to completion"), .github/workflows/mac-build.yml |
| DL-368 | 2026-11-24 | Git is cloud-first: one branch and one pull request per session, never replaced (fixes and catching up with main go onto it as new commits; main merged in, never rebased onto); pull requests merge by squash, by GitHub's auto-merge once CI passes | (asked to research cloud best practices; chose "Squash" and "One branch per session"), CLAUDE.md "Git" |
| DL-369 | 2026-11-24 | `main` is protected by a GitHub ruleset: changes only through pull requests whose CI checks (`relay`, `linux`, `scripts`) passed; no force-push or deletion of `main` | ("Ruleset + auto-merge"), CLAUDE.md "Git" |
| DL-370 | 2026-11-24 | Branches whose pull request closed without a merge are deleted by a workflow (`branch-cleanup.yml`, in the environment `branches`; a pull request keeps its commits), never by a session or through Latchkey on the Mac; tidy.sh and loose-ends.sh count a branch gone from GitHub whose commits a pull request keeps as finished | ("you shouldn't be using latchkey to delete git branches"; chose "Cleanup workflow"), scripts/branch-cleanup.sh |
| DL-378 | 2026-11-24 | Every issue found (by the maintainer, a report, a review, or a test, also before merge) gets an automated regression test that fails without the fix and runs in CI, in the fix's commit; the written state-check case stays for what shows on the installed app | ("oh man what a facepalm": the rule meant regression tests, not only written cases), CLAUDE.md "Every issue becomes a regression case" |
| DL-403 | 2026-11-26 | The Mac CI runs as four jobs side by side (two test programs each, split by measured time; short time-limit tests alone in job 0), so a run takes about 5 minutes | ("split the slow step into parallel jobs, get it to 5 minutes"), docs/cloud-sessions.md |
| DL-408 | 2026-11-26 | One rule for asking: only for a real choice the maintainer hasn't made yet, never for a go-ahead or how to do what is chosen (merges "The maintainer decides" with "don't ask whether or how") | ("One rule"), CLAUDE.md "The maintainer decides" |
| DL-410 | 2026-11-26 | A leftover is a branch nobody has pushed to for 3 days (or an abandoned worktree, a Dependabot update); another session's live branch is never touched; loose-ends.sh skips GitHub branches with a commit in the last 3 days | ("Only abandoned ones"), CLAUDE.md "Nothing left behind", scripts/loose-ends.sh |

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
