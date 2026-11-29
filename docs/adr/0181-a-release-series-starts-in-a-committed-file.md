# 0181. A release series starts in a committed file

- Status: accepted
- Date: 2026-11-28

## Context and problem

Release numbers are tags on commits on main, given by `scripts/release-tag.sh` as the highest
`mac-`/`linux-` tag's patch + 1 (decided 2026-11-04). A new series (major.minor) needed
`NEXT_VERSION=x.y.z` in the environment of a release run, and releases now run only from
`workflow_run` after CI on main ([ADR 0180](0180-releases-run-after-ci-passes-on-main.md)), whose
environment a merge can't set. The process standard (plan F, issue #79) starts a series by editing
one line of a version file.

## Decision drivers

- A merge alone starts a series: no hand-run workflow, no environment variable.
- Parallel sessions still never share a number: git and GitHub's refusal of a taken tag settle it.
- Numbers only rise along main.

## Considered options

### A committed `release-series` file naming each program's major.minor

- Good: the series is reviewed in a PR like any change; the patch number stays out of files, so
  two sessions never write the same number into a file (the reason versions left files).
- Bad: one more file at the repository root.
- Failure modes: a line older than the released series is refused with an error naming both; a
  missing line stops that program's release with an error naming it.

### Keep `NEXT_VERSION`, set by a `workflow_dispatch` input

- Good: no file.
- Bad: a series is a hand-run step outside review, and it races the automatic release of the
  same merge.
- Failure modes: a forgotten dispatch leaves the old series.

## Decision

`release-series` at the repository root holds lines `<program> <major.minor>` (`mac 0.8`,
`linux 0.1`). `release-tag.sh <program>-` reads the line from the commit it releases: newer than
the highest tag's series gives `<series>.0`, the same gives patch + 1, older is refused.
`NEXT_VERSION` is removed.

## Consequences

Starting a series is a one-line PR; the merge's release carries the new number. A program with no
line in the file can't be released. A commit keeps the number it was tagged with.

## Confirmation

`scripts/tests/release_tag_test.sh` (newer series, same series, older series refused, numeric
comparison of 0.10 with 0.8, a program the file doesn't name).

## Retirement proof

Releases numbered some other way (for example from a changelog) that also need no environment.

## Reversal plan

Delete the file and restore patch + 1 from the highest tag; numbers already published stay.
