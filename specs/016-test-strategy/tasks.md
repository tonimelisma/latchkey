# Spec 016: Tasks

Approved by the maintainer 2026-11-26 ("do everything we've aligned on"). `[P]` = can run in parallel.
Each task names its requirements; done means its check passed where it says.

## Pull request 1 (cloud): the gate and the docs

- [x] T1 Two ways to work in CLAUDE.md, cloud-sessions.md, the start hook (D6).
- [x] T2 CLAUDE.md trim and the maintainer's four rule changes; `loose-ends.sh` 3-day rule with its test.
- [x] T3 FR-1607: a development build never offers to move or replaces the installed app;
      `InstallationTests` regression test. Check: GitHub Mac run, unit tests 0 failed.
- [x] T4 FR-1601: Mac tests gate merging. `mac-build.yml` runs on every pull request; job `mac`
      passes when `macos/` didn't change, else only when all four build-and-test jobs passed;
      `continue-on-error` off. Check: pull request #59's run (all green, gate passed); a pull
      request without `macos/` changes: pull request #60's first commit (6c46064), `mac` passed
      15 s after the push with no Mac job started.
- [x] T5 `ci.yml` on pull requests and main only (no double run).
- [x] T6 After merge: the ruleset `main` requires `mac` (the maintainer allowed, 2026-11-26, this once:
      through Latchkey's shell on his Mac with `gh`). Check: the ruleset read back. Done
      2026-11-26 07:4x UTC: ruleset `main` requires relay, linux, scripts, mac (read back).
- [x] T7 FR-1612: measure every workflow's time from push to last check on this pull request
      and main; record in `research.md` §5; report each layer over 5 minutes with its reason.
      Done: a non-Mac change ~3 min; a Mac change ~5 m 25 s without waiting for a machine
      (research §5, with what is left over 5 minutes and why).

## Pull request 2 (cloud; the sandbox's first run needs a local session)

- [x] T8 [P] FR-1603: one harness. Remove `cmd/localcheck`, `cmd/maccheck` + `LiveRelayTests`,
      `cmd/guidecheck`, `make claude-check`, `make mac-check`; their checks move to the sandbox
      (T11) and an eval task (the relay-setup guide). Docs and script tests follow.
- [x] T9 [P] FR-1609, D5: retire `macos/scripts/state-check/` and `safari-check*`; map their
      cases in `docs/regression-coverage.md` (sandbox check, eval task, or the maintainer's checklist in
      `docs/screen-states.md`); CLAUDE.md, commands, development docs follow.
- [x] T10 [P] FR-1604: one place per behavior. Tool names, descriptions and schemas only in
      `relay/e2e/toolsnaps`: trim `PublicToolsTests` to what snapshots don't show; replace tests
      that pin description sentences by their snapshot.
- [x] T11 FR-1605, FR-1606, FR-1610, D3: `make sandbox` (`macos/scripts/sandbox.sh`): build
      Release signed with the sandbox's own self-signed identity, start or reuse a Tart copy of
      `latchkey-eval`, install the build, seed test data, run `cmd/e2e sandbox` (every
      capability, the moved `maccheck` checks), results in `e2e-results/`. `make sandbox-stop`.
      Check: script tests in CI (argument refusals, nothing personal read): `sandbox_test.sh`
      49/49; a real run NOT VERIFIED until a local session runs it.
- [x] T12 FR-1608, D4: `make evals` on the sandbox (local build or `--release`), was
      `weekly-eval.sh`.
- [x] T13 [P] FR-1602: deadline tests on fake clocks (Swift `Clock` injected; Go
      `testing/synctest`); `timing-suites.txt` and `quiet-suites.txt` shrink as suites move.
      Done for `Deadline.first` and `CodeFinder` (Swift `ManualClock`), `DeadlineTests` out of
      both lists; the relay's alert-slot tests in synctest (1.6 s to 0.3 s). Left, each needing a
      clock threaded through app code: CloudFile, LevelChange, SingleCopy, PasswordsExportCleanup,
      ActivityLogScale; real processes stay on real time (FencedBuild, ShellJob, Leftovers).
- [x] T14 The start hook tells a local session to run `make sandbox` after building the Mac app.
- [x] T15 FR-1612 again on pull request 2; STATUS, decisions, README where they change.
- [x] T16 (local session, 2026-11-26) First `make -C macos sandbox` on a Mac with Tart:
      `eval-image.sh` once, then the run; fix what it finds. Then port the rest of
      `relay/e2e/sandbox-checks.md` into `e2e sandbox` (Safari tabs, the fuller per-app groups,
      maps, front app unchanged, no permission prompts), each seen working there. Done on pull
      request #64: the image is made with no person and no window (the permissions written in
      the test Mac, `vm-permissions.zsh`; the maintainer, 2026-11-26: "you can literally do all of those");
      every check ported is seen passing there except the two Latchkey bugs it found that wait on
      the maintainer's decision (`contacts-card-with-note`, `battery`); results, times and every issue
      found in `research.md` §5 and §7. Still to write: the checks `sandbox-checks.md`, "Status",
      lists as not written yet.
- [x] T17 (local session, 2026-11-27) A contact card with a note changed through the Contacts
      app's scripting (the maintainer: "Via Contacts' scripting"; spec 007 FR-722a): Contacts started
      hidden and quit again, no window; unit tests in `ContactsPlacesTests`; the sandbox check
      `contacts-card-with-note` passes, with `front-app-unchanged` and `no-permission-prompts`.
- [x] T18 (local session, 2026-11-27) The full `make -C macos sandbox` on main with "no battery"
      (pull request #66): 21 passed, 0 failed, 6 skipped; `battery` passes (`research.md` §7).
- [x] T19 (local session, 2026-11-27) The checks `sandbox-checks.md`, "Status", lists as not written:
      safari-script-navigation, safari-busy-tab, setup-names-what-is-off, computer-sidebar-row,
      computer-window-buttons, messages-identical-texts, report-from-installed-app,
      headless-chrome-profile, keep-awake-real; each seen passing in the sandbox, or why not.
      Done: all pass but `messages-identical-texts` and `keep-awake-real`, skipped with the
      reason; three Safari bugs found and fixed with tests. Open: `setup-names-what-is-off`
      passed on the image of 2026-11-26, fails on the image that starts each app once
      (`research.md` §7).
- [x] T20 (local session, 2026-11-27) `make -C macos evals` once with the Claude token, pass
      rates reported: 20 of 20 tasks passed every try (60 of 60), held out 4 of 4, the 3 with
      planted instructions 3 of 3 each, the 4 scripted checks passed (`research.md` §7). Two
      earlier runs found a harness bug (fixed with a test) and once a Mac that went offline.
