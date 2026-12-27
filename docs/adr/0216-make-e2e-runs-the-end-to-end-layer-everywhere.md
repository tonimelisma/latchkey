# 0216. `make e2e` runs the end-to-end layer everywhere

- Status: accepted; where it runs is changed by [0256](0256-checks-and-releases-run-on-the-developers-mac.md)
- Date: 2026-11-30

## Context and problem

FR-1610 asks that the same command run a layer in a cloud session, a local session and CI
(`make test`, `make e2e`, `make sandbox`). There was no `make e2e`: `e2e.yml` ran
`go run ./cmd/e2e pick`, then `e2e relay` and the Linux check by the picked outputs, and ci.yml's
Mac job ran `e2e pick` and then `e2e mac -checks ... -derived-data ...`, so a session had no one
command matching CI.

## Decision drivers

- One command a session can type that does what CI does: pick the checks the change selects,
  then run them.
- The picking logic lives in one place, tested in Go, not split between YAML conditions and a
  program.
- The Mac app's checks run only on GitHub's throwaway Mac runner (they use that Mac's home
  folder), never by default on a developer's Mac.

## Considered options

### `e2e run` picks and runs one runner's checks; `make -C relay e2e` calls it

- Good: the workflows shrink to one step each; `e2e run` is unit-tested with stand-in checks
  (what each change selects, a failed check doesn't skip the next one, nothing selected passes).
- Bad: the Linux job now always sets up Go before learning nothing is selected (seconds, on a
  reported job).
- Failure modes: a check name in `relay/e2e/capabilities.json` with no check behind it fails the
  run, naming it.

### A Makefile target that runs `e2e pick` and parses its output

- Good: no new Go.
- Bad: make and shell parsing the picker's text; two places that know the check names.
- Failure modes: a changed output format silently runs nothing.

## Decision

`make -C relay e2e` runs `go run ./cmd/e2e run -base "$(BASE)" -runner "$(RUNNER)"
-derived-data "$(DERIVED_DATA)"`. `BASE` defaults to origin/main (empty: every check),
`RUNNER` to linux (the relay's own tools and the Linux program); `RUNNER=mac` with the job's
`DERIVED_DATA` is ci.yml's Mac step. `e2e pick` stays as a dry run and no longer writes GitHub
job outputs.

## Consequences

e2e.yml is one job, `e2e-linux`, of one check step. A session runs `make -C relay e2e` before
pushing a relay or Linux change where Docker and Chrome are available.

## Confirmation

`relay/cmd/e2e/run_test.go`; `scripts/tests/ci_tools_test.sh` checks that no workflow runs the
checks with `go run`, that both workflows call `make -C relay e2e`, and that ci.yml runs
`make test`.

## Retirement proof

A test runner that picks by changed paths itself.

## Reversal plan

Restore the pick job and its outputs in the workflows; `e2e run` can stay for sessions.
