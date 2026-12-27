# 0212. Release runs are found by the tested commit in their title

- Status: superseded by [0256](0256-checks-and-releases-run-on-the-developers-mac.md)
- Date: 2026-11-30

## Context and problem

Releases run after CI passes on main, as `workflow_run` runs of `CI`
([ADR 0180](0180-releases-run-after-ci-passes-on-main.md)). `script/stage post-merge <PR>` waits
for the releases a merge made and reports them. It listed them with
`actions/runs?head_sha=<merge sha>&event=workflow_run`, but GitHub gives a `workflow_run` run the
default branch's newest commit as its head when it is created, not the commit CI tested (the
release jobs check out `github.event.workflow_run.head_sha` for that reason). When another PR
merged while CI ran, post-merge found no release, or the other merge's.

## Decision drivers

- post-merge reports exactly the runs this merge's CI run triggered, whatever merged meanwhile.
- REST only (the cloud sessions' proxy refuses GraphQL), no job logs to read.
- The release workflows' signing identity (file path, branch) never changes.

## Considered options

### Each release workflow's `run-name` ends with the commit CI tested; post-merge matches it

- Good: the run carries the fact itself, in a field the runs list returns
  (`display_title`); one query, no guessing by time.
- Bad: three workflow files change (only their run titles; not their names, paths or triggers).
- Failure modes: a release workflow without the `run-name` is never found; a test checks that every
  workflow triggered by `workflow_run` has it.

### The first run of each release workflow created after the CI run completed

- Good: no workflow change.
- Bad: when two CI runs finish close together, the first run after one may be the other's; telling
  them apart needs the commit the `changes` job picked, which only its log shows.
- Failure modes: a wrong release reported as this merge's, the very bug.

## Decision

`mac-tag.yml`, `linux-release.yml` and `relay-image.yml` set
`run-name: <name> ${{ github.event.workflow_run.head_sha || github.sha }}`. post-merge lists the
`workflow_run` runs on the default branch created since this merge's first push run and keeps
those whose `display_title` ends with ` <merge sha>`.

## Consequences

The Actions page shows which commit each release run is for. A scheduled CI run on the same commit
triggers skipped release runs with the same title; post-merge counts skipped as fine.

## Confirmation

`scripts/tests/stage_test.sh`: a stand-in `gh` with main moved on during CI, this merge's releases
passing and the next merge's failing (and the reverse), and the `run-name` of every workflow that
`workflow_run` triggers.

## Retirement proof

GitHub's runs API naming the triggering run of a `workflow_run` run.

## Reversal plan

Drop the `run-name` lines and match by head commit again (wrong whenever main moved during CI).
