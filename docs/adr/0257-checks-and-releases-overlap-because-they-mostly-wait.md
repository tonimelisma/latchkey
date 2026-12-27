# 0257: Checks and releases overlap, because they mostly wait

- **Status**: Accepted
- **Date**: 2026-12-26
- **Builds on**: [0256](0256-checks-and-releases-run-on-the-developers-mac.md)

## Context

With everything on one Apple silicon Mac, a change to every part took 16.5 minutes to
check, and a merge 3.5 minutes to become a release. Measured on 2026-12-26:

| Step | Before | What it spends its time on |
| --- | --- | --- |
| The Mac app's page tests, in 3 programs | 518 s | Waiting for pages and time limits; the processor 70 to 90% idle |
| Debian, then end to end, each starting Docker | 86 s to 134 s, then 121 s | Waiting for servers to start and packages to install |
| Scripts and security; then relay and Linux | 74 s, then 72 s | Computing, on part of the cores |
| The Mac app's other tests | 57 s | Computing; then short time limits, alone on purpose |
| A release: Linux, then the Mac app | 34 s, then 172 s | 146 s of the second is one optimized build of the app |

## Decision

- The page tests run in 10 programs, one test at a time in each. `shard-suites.py measured` renews the
  suites' times from a run, so that the groups end together.
- `script/ci` has two stages: everything but the Mac app, side by side; then the Mac app alone.
- Commands that need Docker share one machine; the last to end stops it (`script/with-docker`).
- `script/release` releases the three programs side by side, and none whose only changes are tests and what
  runs them: Mac 0.8.315 was 0.8.314 again, three minutes' work and an update for nothing.
- No test is left out, and none gets a longer time limit.

## Consequences

- Good: the first full run took 6 minutes: 2 for everything but the Mac app, then 4 for the Mac app (it was
  9.8), with all 1,279 of its tests passing.
- Bad: for the first 2 minutes the Mac is fully busy, so other work on it is slower.
- Failure modes: a test that passes alone but not beside others. It is fixed, not run again until it passes.

## Alternatives

- *12 programs*: passed too, but leaves less room for whatever else the Mac is doing.
- *The Mac app's tests beside the rest*: its short time limits then measure the other checks.
- *Xcode's compilation cache for the release*: 139 s instead of 146 s, so not worth trusting a cache with
  what is shipped.
- *Optimizing the app file by file*: would use all cores, but changes the program people get.
- *Checking only the suites a change touches*: misses what a change breaks elsewhere.
