# 0224. CI tests a tree once, and the full suite runs only in CI

- Status: superseded by [0256](0256-checks-and-releases-run-on-the-developers-mac.md)
- Date: 2026-11-29

## Context and problem

Sessions ran `script/verify` (every relay, Linux, script and process check) before each push,
then CI ran the same checks again on the pull request, again on a description edit, and again
on main after the merge. Only the Mac jobs skipped a tree they had already tested, with an
artifact of their own (`mac-tested-<tree>`, ADR 0175), so a description edit still re-ran the
relay's race-detector suite and Semgrep, and the push to main re-ran everything but the Mac
tests. The same tree proves nothing new the second time. Requirements: FR-1613, FR-1612
([requirements/test-strategy.md](../requirements/test-strategy.md)).

## Decision drivers

- A commit's testing finishes within 5 minutes of the push (FR-1612); a session's turn is not
  spent waiting on a suite CI runs anyway.
- One mechanism for "already tested", shared with the other repositories (the process kit's
  `script/ci-tested-tree`).
- The releases keep publishing from main: the relay image (signed by `relay-image.yml` on
  `refs/heads/main`, which hosts verify), the Linux release and the Mac release, whether or not
  CI skipped the tests.

## Considered options

### The kit's tested-tree check for every slow job (chosen)

- Good: one `tested` job reads whether an artifact `ci-passed-<tree>` exists, which `CI gate`
  uploads after every job passed; the relay, Linux and script jobs and the Mac tests skip such a
  tree. A description edit, a re-run and the merge of an up-to-date pull request test nothing
  again; a pull request that is behind main is a different tree on main and is tested in full.
  The scheduled and manual runs always test.
- Bad: a skipped main run is only as good as the pull request's run on that same tree (which is
  the point: it is the same code against the same base).
- Failure modes: a missing or expired artifact means every job runs (the safe side).

### Keep the Mac-only artifact and add more of the same

- Bad: two mechanisms that can disagree; the Mac one recorded a tree when the Mac jobs passed,
  not when `CI gate` did.

### Require pull requests to be up to date and skip main entirely

- Bad: every merge of an older pull request waits for an update-branch and a full re-run;
  main's run is what releases, so it can't be skipped.

## Decision

Every slow job in `ci.yml` needs `tested` and runs only when the tree hasn't passed. On a push
to main a tested tree whose `macos/` changed still builds the Mac app in job 0 (no tests), so
the compilation cache that every pull request starts from is saved. The release workflows
trigger on CI's success on a push to main and build what they publish from the commit, so
nothing they need comes from the skipped jobs. Sessions run locally only the tests they wrote
or touched and the seconds-long checks; `script/verify` is what CI runs, not a pre-push step.
This replaces ADR 0175's `mac-tested-<tree>` artifact.

## Consequences

- A merge of an up-to-date pull request reaches its release minutes sooner; a pull request
  behind main is tested again on main, and a red main is fixed first.
- Concurrency: a pull request's newer push cancels its run; every main run has its own group,
  so none waits behind or cancels another.

## Confirmation

`scripts/tests/ci_tested_tree_test.sh` (FR-1613: the decision for every event, and the lookup
against a stand-in GitHub). The pull request that made this change quotes a run whose slow jobs
were skipped after a description edit.

## Retirement proof

Show that CI's duration no longer matters (FR-1612 retired) or that a skipped tree let a failure
reach main that a re-run would have caught.

## Reversal plan

Remove the `tested` job and the `needs`/`if` lines from the slow jobs; every run tests
everything again. Nothing else depends on it.
