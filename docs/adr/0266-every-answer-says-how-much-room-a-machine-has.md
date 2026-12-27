# 0266: Every answer says how much room a machine has

- **Status**: Accepted
- **Date**: 2026-12-27

## Context

A full disk showed only as commands failing in odd ways. The maintainer asked for a server's health in every answer, then
for the Mac's too (2026-12-27).

## Decision

The state a machine sends with each heartbeat has `health`, and the relay ends the state line with it (FR-065b). It
gives numbers and no warnings: the AI judges (Constitution X). Free memory is what programs can still get: the
kernel's `MemAvailable` on Linux; on the Mac, all but Activity Monitor's "Memory Used".

## Alternatives

- **A status tool**: the AI has to think of asking, which is what went wrong.
- **Only when something is low**: shorter, but Latchkey would decide what low means.
- **Read at each answer**: up to 15 seconds fresher, for a reading on every call.

## Consequences

- Every answer is about 25 tokens longer.
- A disk that a command just filled can show up to 15 seconds late.
- On a server, only the file systems of `/`, `/home` and `/var` are told. Asking a dead network mount can block for
  ever, so the reading runs beside the connection and a state waits a second for it at most.
