# Test strategy and two ways to work: requirements

Spec 016. The how is in [the design](../design/test-strategy.md), each decision in [the ADRs](../adr/README.md) of plan 016.
Each requirement is one `- **ID**` item ending `[verified]` (a test carries
`Validates: <ID>`) or `unverified: <why>`. Withdrawn requirements are kept, undeclared, at
the end as the record. Some items still carry dated notes of how they came to be; the
requirement is the sentence they qualify.

Status: choices made on 2026-11-26 (below); plan in `docs/design/test-strategy.md`, for his review before
tasks. Research, the inventory and sources: `docs/research/2026-11-25-test-strategy.md`.

## Problem

decided 2026-11-26: "you don't really have a proper test strategy here ... it's a bit of a
hodgepodge of different tests. some outside of sandbox, some inside, overlaps ... let's
streamline as much as possible. speed is essential, but it needs to be ecologically valid."

The inventory (`docs/research/2026-11-25-test-strategy.md` §1) shows it: the same setup is built in seven harnesses, files,
shell and the own browser are checked three or four times while Notes, Calendar, Messages and
the rest are checked only against stand-ins; nothing that runs today uses real macOS permissions
or a built app; the Mac's tests don't gate merging; every check with real Claude, real
permissions or a real screen state depends on someone running it by hand, and none has run.

Development also runs two ways now (decided 2026-11-26: "dual process, depending on where the
session runs"): cloud sessions first, with no Mac; and sessions the maintainer starts in Claude Code on
his Mac, which do have one and should use it: "if you've built something, you should run tests
if you're local and thus have access to the mac."

## The maintainer's choices (2026-11-26)

- Two ways to work. A cloud session has no Mac: it never uses Latchkey to reach the developer's own Mac
  while developing (building, testing, starting the updater), except a live check the maintainer asks for
  in that session ("Allowed when I ask"). A local session is Claude Code started on the Mac, and
  runs on the Mac whatever the change needs.
- Both ways are described in CLAUDE.md itself ("All in CLAUDE.md").
- No virtual Mac: the Tart one was removed on 2026-12-26 ("get rid of tart",
  [ADR 0259](../adr/0259-no-virtual-mac-and-a-small-docker.md)).
- The Mac app's tests block merging, once the tests that measure real time use fake clocks
  ("Yes, block merges").
- The hand-run kits that don't run (screen-state cases on his Mac, `claude-check`, `mac-check`,
  `guidecheck`, `safari-check`) are retired; a fixed bug's test goes in the lowest layer that reproduces it ("Retire and
  fold in").
- CLAUDE.md trimmed under ~200 lines with every rule kept, and rule changes proposed to the maintainer one
  by one ("Trim and rethink rules").

## Proposed layers (each fake checked by a real layer above it)

| Layer | Proves | Real / stand-in | Runs | When | Budget |
|---|---|---|---|---|---|
| 1. Fast | logic, parsers, deadlines, the protocol's golden messages, tool snapshots | stand-ins, fake clocks | cloud, local | every change; gates merging | < 5 min per area |
| 2. Integration | relay as a real MCP server with a real client; the Linux program installed; the app's tool code over a real relay | real processes on one machine; pretend far side | local, cloud (all but the Mac app) | before every push, by changed paths; gates merging | < 5 min |
| 3. the requester's conditions | locked, lid closed, his real accounts and sites | everything real | The maintainer's Mac | when the maintainer runs or asks for it; and evidence recorded during real use | — |

### Requirements (EARS; IDs stable)

- **FR-1601** Before a commit is pushed, `script/ci` shall have run the fast and integration layers for the
  changed areas on it; a failure in either shall block the push and the merge. [verified]
- **FR-1602** Tests shall not assert on wall-clock time; time-dependent logic shall run on a
  fake clock, so the fast layer passes on a busy computer as on an idle one. [verified]
- **FR-1603** One end-to-end harness (`relay/cmd/e2e`) shall build the private relay, sign-up
  and pairing used by every end-to-end check; the other harnesses are folded into it or removed
  (`docs/research/2026-11-25-test-strategy.md` §1, finding 4). [verified]
- **FR-1604** Each behavior shall be pinned in one layer: a capability turned off in the
  integration layer only. Tool descriptions are not pinned by any test (2026-11-26: the
  snapshots were removed, decided: "That's a stupid check. Remove it"). unverified: a rule for where a test goes, judged in review; no code to test
- **FR-1607** A development build shall never offer to move itself into Applications, and a
  move shall never replace an app with another bundle identifier (the installed
  `/Applications/Latchkey.app` included) (bug found 2026-11-26, `docs/research/2026-11-25-test-strategy.md` §3). [verified]
- **FR-1609** A fixed bug's regression test shall live in the lowest layer that reproduces it
  (fast or integration), and run automatically in that layer. The screen-state
  kit (macos/scripts/state-check/) and the other hand-run kits are retired (decided 2026-11-26). unverified: a rule for where a regression test goes, judged in review (docs/regression-coverage.md); no code to test
- **FR-1610** The same command shall run a layer in a cloud session, a local session, and `script/ci`
  (`make test`, `make e2e`). [verified]
- **FR-1611** A row in the requester's conditions (locked, lid closed, his accounts) shall stay NOT
  VERIFIED until it was seen in that condition on his Mac (CLAUDE.md, "Done means the maintainer's
  conditions"). unverified: a rule for how a session reports the requester's conditions (CLAUDE.md, Done means the requester's conditions); no code to test

- **FR-1612** All testing of a commit shall finish within 5 minutes of
  the moment the developer's work is ready (the push, or the local run's start); where a layer
  can't, the reason is measured and reported to the maintainer (decided 2026-11-26: "each commit wraps up in
  5 minutes of testing from the moment dev works ... local and CI together, everything").
  Measured and reported 2026-11-26 (research §5): a Mac change ~5.5 min when a macOS machine is
  free, on GitHub; the maintainer kept four Mac jobs ("Keep 4 jobs, ~5.5 min") over five jobs or paid runners.
  On the developer's Mac the Mac app's checks take longer than
  5 minutes since 2026-12-26 (ADR 0256). unverified: a time measured by hand and reported (research section 5); no test asserts the checks' duration
- **FR-1613** When a part of the checks already passed for the content it depends on, in any worktree of
  the clone, `script/ci` shall not run it again, except the security checks on another day
  ([ADR 0256](../adr/0256-checks-and-releases-run-on-the-developers-mac.md)). [verified]

## Success criteria

- A pull request's checks finish within 5 minutes of the push (FR-1612) and are green on main.
- No test touches the maintainer's real data, the installed app, or his screen.

## Out of scope

The lid closed and the maintainer's real accounts in any automated layer; a weekly or scheduled run
(decided 2026-11-25).

## Withdrawn requirements (record)

Not current behavior; kept so the IDs and their reasons stay findable.

- FR-1605: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) When a local session has built the Mac app, it shall run the sandbox Mac layer on
  that build before calling the change done, and quote the result with the build, the time and
  what was seen.
- FR-1606: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) The sandbox Mac shall never read or change the maintainer's real data or accounts, never
  touch the installed Latchkey, and never take the screen, pointer or keyboard while he may be
  using the Mac (Constitution IV). It runs in a Tart virtual Mac with the local build installed
  (decided 2026-11-26).
- FR-1608: (withdrawn 2026-12-26: the virtual Mac is removed, "get rid of tart", ADR 0259) Evals shall run in the sandbox Mac against the local build or the newest release,
  be scored on the end state, and be reported as pass rates; they never block a merge.
