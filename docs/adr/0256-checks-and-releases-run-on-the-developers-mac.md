# 0256. Checks and releases run on the developer's Mac, and GitHub runs nothing

- Status: accepted
- Date: 2026-12-26

## Context and problem

Every check and release ran in GitHub Actions. Its macOS machines were rarely free, so changes to the
Mac app waited for hours to be checked and released. Decided 2026-12-26: "Move to local CI and release
from now on, in this PR. NO MORE GITHUB ACTIONS FOR ANYTHING". This replaces
[ADR 0180](0180-releases-run-after-ci-passes-on-main.md),
[ADR 0212](0212-release-runs-are-found-by-the-tested-commit-in-their-title.md) and
[ADR 0224](0224-ci-tests-a-tree-once.md), and changes who runs the layers of
[ADR 0167](0167-the-per-pull-request-workflow.md), [ADR 0174](0174-fast-layer-gates-on-fake-clocks.md),
[ADR 0175](0175-one-end-to-end-harness.md) and [ADR 0216](0216-make-e2e-runs-the-end-to-end-layer-everywhere.md).
Requirements: FR-1601, FR-1610, FR-1613 ([requirements/test-strategy.md](../requirements/test-strategy.md)),
FR-1060, FR-911.

## Decision drivers

- A check starts when the change is ready, not when a machine is free.
- Nothing untested reaches main or a release, as before.
- Installed Macs, servers and relays keep trusting what is published.
- No running cost.

## Considered options

### The developer's own Mac (chosen)

- Good: always there, free, and as fast as the hosted machines.
- Bad: one computer; it is busy while the checks run, and no second computer confirms a result.
- Failure modes: the Mac is off, and nothing is merged or released until it is on.

### Rented Mac machines (GetMac, Blacksmith, Namespace, Codemagic)

- Good: the Mac stays free.
- Bad: a monthly cost, and still GitHub Actions for most.
- Failure modes: the same queue, at another company.

## Decision

- `script/ci` runs each part of the checks that the commit's changed files need, each with a time limit,
  and records in the clone which part passed for which content. The same content is never tested twice, in
  any worktree. The security checks count for one day.
- A push hook (`.githooks/pre-push`; `script/setup-hooks` installs main's copy of it in git's own folder, so a
  branch can't bring hooks that run by being checked out) refuses to push a commit that hasn't
  passed. A commit is never blocked: work in progress may be saved.
- main takes a merge only with the status `CI gate` on the pull request's newest commit, which
  `script/stage pre-merge` sets after it found the commit's record.
- `script/release` releases what changed since the last release, from a checkout of its own at a commit on
  main that passed. One failed program doesn't hold up the others.
- The keys come from the release vault when a release runs. The Mac app keeps its certificate, so installed
  copies keep their permissions and pairing; the Linux program keeps its Ed25519 key.
- Relay images were signed by the workflow's own identity, which ends with the workflow. They are signed
  with a key in the release vault that can't be taken out of it (`latchkey-image-signing`), and its public
  half is committed as `image-signing-key.pub` in `relay/`. `scripts/release-images.sh` publishes nothing
  while that file is missing.
- The Linux program's build attestations end: only GitHub's machines can make them. A release is checked
  after publishing with the key installed servers use.

## Consequences

The signature on an image or program says that whoever holds the release vault published it, not any more
that GitHub built it from main. A server that checks the old identity takes no new image until it is told
to trust the key; it keeps running the one it has. A cloud session can check everything but the Mac app and
can't merge or release: a session on the Mac does.

## Confirmation

`scripts/tests/ci_test.py` (records, time limits, the push hook, that no workflow exists),
`scripts/tests/release_test.sh`, `scripts/tests/stage_test.sh`, `linux/cmd/sign/main_test.go`.

## Retirement proof

Show that the Mac can't keep up (checks wait for each other most days) or that a second developer needs
to merge or release.

## Reversal plan

Add a workflow that runs `script/ci` and one that runs `script/release`; both are ordinary commands. The
images' signing identity would change once more.
