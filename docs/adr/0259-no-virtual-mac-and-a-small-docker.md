# 0259: No virtual Mac for tests, and a small Docker that deletes its stale images

- **Status**: Accepted
- **Date**: 2026-12-26
- **Builds on**: [0256](0256-checks-and-releases-run-on-the-developers-mac.md), [0257](0257-checks-and-releases-overlap-because-they-mostly-wait.md)
- **Replaces**: the virtual Mac and what ran only in it:
  [0169](0169-the-weekly-run.md), [0170](0170-the-prepared-image.md), [0171](0171-results-and-the-reminder.md),
  [0172](0172-tasks.md), [0176](0176-the-sandbox-mac.md), [0177](0177-evals-in-the-same-sandbox.md)

## Context

The checks used two tools for virtual machines:

- **Tart** ran a virtual Mac: the built app against Apple's real apps with test data, and real Claude doing
  about 20 tasks. It was run by hand, was part of no gate, and needed about 40 GB.
- **Docker**, through Colima on a Mac, runs the Linux program's tests on a real Debian with systemd and
  builds the relay's image. Its machine could grow to 40 GB and nothing deleted old images. The test image
  was 1.28 GB, most of it a C compiler and headers that no test uses.

The maintainer: "get rid of tart. limit docker to the minimum", and of Docker: "stale images need to be
deleted as part of normal devops process".

## Decision

- Everything that existed for the virtual Mac is removed: its scripts, checks, tasks, scoring, results and the
  requirements that described them (kept as withdrawn, as the record).
- The Debian test image starts from Debian's slim image and takes only Go's own folder from Go's image.
- Docker's machine may use 10 GB of disk and 3 GB of memory at most.
- When the last command that needs Docker ends, `script/with-docker` deletes the images and build cache
  that are more than a week old and unused, with Docker's own `docker system prune`, then stops the machine.

## Measurements (2026-12-26)

| | Before | After |
| --- | --- | --- |
| The Debian test image | 1.28 GB | 0.55 GB |
| Disk the machine may use | 40 GB | 10 GB |
| Memory the machine may use | 5 GB | 3 GB |

Debian's tests and the end-to-end checks together, from an empty machine, used at most 3.3 GB of disk and
0.9 GB of memory, and passed.

## Consequences

- **Good**: one tool fewer to install and keep, and Docker's disk can't creep up.
- **Bad**: no automated check runs the Mac app against the real Notes, Calendar, Contacts, Reminders, Messages
  or Safari. Tests check Latchkey's own code against stand-ins; `docs/regression-coverage.md` marks those
  cases "parts only". A change in one of Apple's apps shows up in use or in a problem report.
- **Failure modes**: a week of unusually many image changes fills the 10 GB: the build fails with "no space
  left on device", and `colima delete --data latchkey` starts over. The prune is allowed to fail, and then
  only the disk limit holds.

## Alternatives

- **Keep the virtual Mac's scripts for whoever wants them**: code nobody runs goes wrong unnoticed.
- **Delete every image after each run**: the least disk, but each run downloads and rebuilds the image.
- **Apple's `container` instead of Colima**: another tool to learn, and `docker buildx` publishes the relay's image
  for two architectures with its attestations today.
