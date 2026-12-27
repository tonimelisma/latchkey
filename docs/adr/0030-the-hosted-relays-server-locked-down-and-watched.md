# 0030. The hosted relay's server: locked down and watched (2026-11-21)

- Status: accepted
- Date: 2026-11-21
- Alias: plan 001 D29, "D29. The hosted relay's server: locked down and watched (2026-11-21)"

## Context and problem

Decision D29 of spec 001's plan (Core: connect Claude to the Mac); requirements in
[requirements/core.md](../requirements/core.md). Requirement IDs it cites: FR-082.
The design it belongs to: [design/core.md](../design/core.md).

## Decision


The hosted relay's key file and database are only as safe as its server, so the server is hardened,
watched and updated automatically. How is kept privately, outside this repository. The relay shares
a network with its reverse proxy alone, so FR-082's trusted proxies are that proxy only.

## Confirmation

The tests that validate the requirements it cites:

- `relay/internal/account/account_test.go`
- `relay/internal/server/alerts_test.go`
- `relay/internal/server/guard_test.go`

## Retirement proof

Not recorded when the decision was made (migrated from the plan). Before retiring it,
show that the requirements it cites are met another way or withdrawn.

## Reversal plan

Not recorded when the decision was made (migrated from the plan); write one when this
decision is next revisited.
