# 0196. Decision log: test strategy and two ways to work

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-11-26 to 2026-11-27 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
test strategy and two ways to work, whose current behavior is in [the test-strategy requirements](../requirements/test-strategy.md). Each row keeps its alias `DL-NNN`, its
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
| DL-404 | 2026-11-26 | Two ways to work, by where the session runs: cloud sessions first, with no Mac (the Mac app built and tested only on GitHub's Mac runner); local sessions are Claude Code started on the maintainer's Mac and run there what needs a Mac, including tests after building. A cloud session never uses Latchkey to reach the MacBook while developing (no builds, tests, updater requests or screenshots through it), except a live check the maintainer asks for in that session (supersedes the `shell_run` build route of 2026-11-21) | ("dual process, depending on where the session runs"; "never via latchkey MCP access to my macbook from the cloud env during dev process"; "Allowed when I ask"), CLAUDE.md "Two ways to work", spec 016 |
| DL-406 | 2026-11-26 | Test strategy in five layers (fast, integration, sandbox Mac, evals, the requester's conditions); the sandbox Mac is a Tart virtual Mac with the local build, run by a local session after every Mac build; the Mac app's tests block merging once the timing tests use fake clocks; the hand-run kits that don't run (state-check, claude-check, mac-check, guidecheck, safari-check) are retired and folded into the sandbox Mac and eval tasks; a fixed bug's test goes in the lowest layer that reproduces it (replaces "add a cases.json case") | ("Virtual Mac (Tart)", "Yes, block merges", "Retire and fold in"), spec 016 |
| DL-412 | 2026-11-26 | The sandbox Mac signs its builds with its own self-signed identity, made on the Mac that runs it; never the owner's certificate or `Local.xcconfig`, so no test layer depends on one person's Mac, files or Apple account | ("is there some weird dependency on my local macbook? does it use Local.xcconfig? ... completely against everything we've discussed"), spec 016 plan D3 |
| DL-413 | 2026-11-26 | The ruleset `main` also requires the check `mac` (the Mac app's build, lint and tests, passing at once when `macos/` didn't change); set through `gh` on the maintainer's Mac via Latchkey, which the maintainer allowed this once | ("for github, you can this one time use latchkey MCP to make the change"), spec 016 T6 |
| DL-414 | 2026-11-26 | A changed tool snapshot (what Claude sees of a Mac tool) blocks merging: the snapshot comparison is part of the required check `mac`; the Mac app's other end-to-end checks stay reported and run in mac-build.yml's job 3 on its build (no fifth macOS job) | ("Yes, snapshot diff blocks"), spec 016 plan D2 |
| DL-415 | 2026-11-26 | After a merge, main skips the Mac tests when its code is exactly the tree its pull request passed, and only builds for the cache | ("Skip if identical"), spec 016 plan D2 |
| DL-416 | 2026-11-26 | CI keeps four Mac jobs per run (about 5.5 min for a Mac change when a machine is free; non-Mac changes about 3 min), so one of the account's five macOS machines stays free for other work; not five jobs, not paid larger runners | ("Keep 4 jobs, ~5.5 min"), spec 016 FR-1612, research §5 |
| DL-419 | 2026-11-27 | A contact card with a note (which macOS lets only apps with Apple's Contacts notes entitlement change) is changed through the Contacts app's own scripting, in the background, with no Contacts window (checked in the sandbox Mac) | ("Via Contacts' scripting"), spec 016 research §7 |
| DL-420 | 2026-11-27 | A local session runs the full sandbox (about 7 minutes) after every Mac build, not a quick subset: the accepted exception to the 5-minute target | ("Always the full run"), spec 016 FR-1612 |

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
