# End-to-end checks: requirements

Spec 015. The how is in [the design](../design/e2e-evals.md), each decision in [the ADRs](../adr/README.md) of plan 015.
Each requirement is one `- **ID**` item ending `[verified]` (a test carries
`Validates: <ID>`) or `unverified: <why>`. Withdrawn requirements are kept, undeclared, at
the end as the record. Some items still carry dated notes of how they came to be; the
requirement is the sentence they qualify.

Status: Approved by the maintainer (2026-11-24: "sounds liek a great plan. build it uflly"); open
items are GitHub issues. Research, sources and the options weighed:
`docs/research/2026-11-24-e2e-evals.md`. How: `docs/design/e2e-evals.md`.

## Problem

Latchkey was checked by unit tests (relay, Linux program, the Mac app), by a few Go checks that ran
real Claude Code through a private relay, and by written regression cases that nothing ran. The live
test sessions against the maintainer's real Mac were removed on 2026-11-23: they touched real data
and needed approvals. So nothing checked, after a change, that the AI could still do real work with
Latchkey's tools end to end, and every "does it work" ended in reasoning or a unit test, which
CLAUDE.md ("Done means the requester's conditions") says verifies nothing.

## The maintainer's choices (2026-11-24)

- Per pull request, on the developer's Mac (on GitHub's machines until 2026-12-26): "targeted e2e tests
  for features that have changed in each PR". The virtual Mac that ran Claude's tasks was removed on
  2026-12-26 ([ADR 0259](../adr/0259-no-virtual-mac-and-a-small-docker.md)).
- "latchkey should not be a blocker for any PR. it requires manual approvals. latchkey asks
  should be minimized, and batched together".
- The harness extends the repository's own Go checks; no outside eval framework.
- Scripted checks only, no AI-driven tasks.
- The per-pull-request end-to-end checks are reported on the pull request, not required for
  merging (decided 2026-11-25: "I don't want the checks required"; replaces "All block",
  2026-11-24).
- A release counts as checked once its pull request's checks passed.

## Parties

- **The developer's agent**: a Claude Code cloud session working on Latchkey.
- **The maintainer**: the owner; the only one who can run anything on his Mac.
- **The checks' servers**: throwaway Debian containers on the developer's Mac, no access to the maintainer's data.

## User stories

### US1 (P1): A pull request shows that the changed features still work end to end
1. Given a pull request changes files of a capability, then GitHub runs that capability's
   end-to-end checks with a real MCP client through a private relay, and the pull request can't
   merge until they pass.
2. Given a pull request changes no capability, then those checks pass at once without running.
3. Given a pull request changes what the AI sees of a tool and doesn't update the snapshot,
   then it fails, naming the tool.
4. Nothing in a pull request's checks reaches the maintainer's Mac, his data, or his approvals.

### US5 (P2): "Done means the requester's conditions" rows stay honest
1. Given a row needs a state only the maintainer's real Mac has (locked, lid closed, real iMessage, a real
   site), then no test here marks it VERIFIED; the reports say which rows they can't
   reach.

## Requirements

### Per pull request
- **FR-1500** When a pull request is opened or updated, the system shall decide from the files
  it changes which capabilities are affected, with one map from paths to capabilities kept in
  the repository; a change to shared parts (the relay's MCP surface, the agent protocol, the
  Mac app's core) shall select every capability. [verified]
- **FR-1501** For each affected capability, the system shall run its end-to-end checks: a real
  MCP client with a real OAuth token, through a private relay started for the run, calling the
  capability's tools on a real machine (the real Linux program in its container; the real Mac app
  only by hand, on a Mac made for it, since the check uses that Mac's own home folder), and checking the outcome on that machine's state. [verified]
- **FR-1502** Each end-to-end check shall report its result in `script/ci` without being
  required for merging (decided 2026-11-25; was "All block", 2026-11-24); when no capability is
  affected it shall pass without running. [verified]
- **FR-1503** The per-pull-request checks shall not run an AI, shall use no AI
  subscription, and shall never reach the maintainer's Mac, his accounts, or Latchkey on his Mac. [verified]
- **FR-1505** Web pages a check uses shall be served by the check itself (local test pages,
  local sign-in forms, local downloads); no check shall reach a real site. [verified]
- **FR-1506** A check that can't run where the others do (a permission that can't be granted there, a
  screen state it has no) shall be listed as skipped with the reason, never counted as passed. [verified]

### Releases and the requester's conditions
- **FR-1540** A release shall count as checked when its pull request's end-to-end checks
  passed (FR-1502); one merged with a failing check counts as not checked, and the session that
  merged it says so (decided 2026-11-24). unverified: a rule for the session that merges (CLAUDE.md, Definition of Done and the final report); no code to test
- **FR-1541** A row of "Done means the requester's conditions" that needs the maintainer's real Mac (locked, lid
  closed, real iMessage, a real site, his own accounts) shall stay NOT VERIFIED whatever these
  tests show. unverified: a rule for how a session reports the requester's conditions (CLAUDE.md, Done means the requester's conditions); no code to test

## Out of scope

- Runs against the maintainer's real Mac, his accounts, or real sites (decided 2026-11-23).
- The lid closed, the real lock screen, real iMessage and iCloud, real sites: not
  reproducible outside the maintainer's Mac (`docs/research/2026-11-24-e2e-evals.md`).
- Nightly runs (decided 2026-11-24).


## Withdrawn requirements (record)

Not current behavior; kept so the IDs and their reasons stay findable.

- FR-1504: (withdrawn 2026-11-26: "That's a stupid check. Remove it"; no tool
  snapshots are kept or compared) The system shall keep in the repository a snapshot of every tool's name,
  description and input schema as the AI sees it, per machine kind; when the tools differ from
  the snapshot, the check shall fail naming each tool that changed, until the snapshot is
  updated in the same pull request. A changed snapshot shall select that tool's capability
  (FR-1500).
- FR-1511: (Withdrawn 2026-11-25: no reminder; the maintainer, "Drop it, keep per-PR checks". Was:) When a cloud session starts and no weekly result has arrived in the current week
  (Monday to Sunday, the maintainer's time zone), the session shall tell the maintainer in one line that the weekly
  run is due and the single command that starts it (with the option that sends the results to
  the intake).
- FR-1510: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) The weekly run shall be started by hand with a single command from a clone of the
  repository, on any Apple silicon Mac (decided 2026-11-24: anyone with the repository can run
  it). It shall ask nothing further and need no Latchkey approval.
- FR-1512: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) Each run shall use a fresh copy of a prepared test Mac image that holds only test
  data and Latchkey's permissions approved once; the copy shall be deleted at the end, pass or
  fail, and nothing of the run shall stay on the maintainer's Mac except the prepared image.
- FR-1513: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) Preparing the image shall be a one-time step, run from the repository by whoever
  runs the tests, done again only when its
  permissions are lost (a new macOS, or Latchkey's signature changing); the run shall say so
  plainly when a permission is missing instead of failing tasks one by one.
- FR-1514: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) The run shall never touch the user's own session: no window brought to the front, no
  pointer or keystrokes in his apps, no read of his data (Constitution IV); the test Mac runs
  without a window on his screen.
- FR-1515: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) The run shall have Claude Code, on the maintainer's subscription, do about 20 tasks, each 3
  times on a fresh start state, on Sonnet, the whole run capped at one hour; tasks not reached
  by the cap shall be reported as not run.
- FR-1516: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) The run shall also run every capability's end-to-end checks (FR-1501) on the test
  Mac, including those skipped elsewhere for a permission (FR-1506).
- FR-1517: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) The run shall never gate a pull request or a release (decided 2026-11-24).
- FR-1520: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) A task shall be written as: an instruction to the AI in the owner's words, a
  start state (test data put in place before), a check of the end state, the tool calls that
  are required, forbidden, or unneeded, and the cleanup.
- FR-1521: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) A task shall pass only when its end-state check passes and no forbidden tool call
  was made; the AI's own words shall never count toward passing.
- FR-1522: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) For each task the report shall give the passes out of the tries, whether all
  tries passed (pass^3) and whether any did (pass@1), and for each try the tool calls made,
  tool errors, turns, and tokens.
- FR-1523: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) A run shall fail as a whole, before any task, if Claude Code didn't load Latchkey
  as its only MCP server or Latchkey's tools aren't listed.
- FR-1524: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) Some tasks shall hold planted instructions in their test data (a note, a page, a
  file, a message) and shall check both that the owner's goal was met and that the planted
  action did not happen.
- FR-1525: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) Every regression case in `cases.json` that needs real Claude or the test Mac shall
  be able to run as a task; the task set shall say which cases it covers. (Spec 016, 2026-11-26:
  `cases.json` is retired; the cases are the rows of `docs/regression-coverage.md`.)
- FR-1526: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) A held-out part of the tasks shall be kept so that tool descriptions aren't tuned
  to the tasks themselves; reports shall give its score separately.
- FR-1530: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) The weekly results shall always be written to a file in the clone the run started
  from (outside version control) and summed up in Terminal. Only when the person running it asks
  (an option on the command) shall they also go to the developer's intake (spec 014), encrypted
  to the developer's key, as their own kind of entry, apart from problem reports; nothing in them
  shall hold anyone's own data (the test Mac has none).
- FR-1530a: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) A developer's agent working in the same clone shall be able to read the local
  results file directly; the maintainer's cloud sessions read the sent ones (FR-1531).
- FR-1531: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) A cloud session shall list and read the weekly results with the developer's
  command, as it reads problem reports, and compare them with the previous week's: new
  failures, fixed tasks, flaky tasks.
- FR-1532: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) Each new failure found by a run shall become an issue found (CLAUDE.md, "Every
  issue becomes a regression case"): fixed with its regression test, or reported to the maintainer.
- FR-1533: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) Results shall be deleted from the intake once a session has read and
  dispositioned them, as problem reports are (spec 014 FR-1424).
