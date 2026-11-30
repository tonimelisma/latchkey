# 0213. The Linux check is `e2e linux`, on the one private relay

- Status: accepted
- Date: 2026-11-30
- Amends: [0175](0175-one-end-to-end-harness.md)

## Context and problem

FR-1603 asks for one end-to-end harness, `relay/cmd/e2e`, building the private relay, sign-up
and pairing every end-to-end check uses ([ADR 0175](0175-one-end-to-end-harness.md)).
relay/cmd/linuxcheck was a second program: it opened its own store, built its own server and
signed up by itself instead of using `internal/e2erelay` (issue #2).

## Decision drivers

- One owner of "start a private relay": a change to it (a server option, the mailer, the
  listener) reaches every check at once.
- The check itself keeps what only it needs: the relay reachable from a container, the Debian
  container, install.sh.

## Considered options

### Move the check into `relay/cmd/e2e` as `e2e linux`, on `newOwner` and `e2erelay`

- Good: one program, one start-up; the same flags (`-claude`, `-model`, `-keep`).
- Bad: `cmd/e2e` grows by one file.
- Failure modes: a new program starting its own relay again; `TestOnlyE2erelayStartsAPrivateRelay`
  fails on any `server.New` or `store.Open` under `relay/cmd/` outside the relay itself.

### Keep `cmd/linuxcheck` as its own program, calling `e2erelay.StartPrivate`

- Good: smaller diff.
- Bad: still a second harness with its own flags and entry point, which FR-1603 removes.
- Failure modes: drift between the two programs' sign-up and pairing.

## Decision

`go run ./cmd/e2e linux` replaces `go run ./cmd/linuxcheck`. It starts its relay with
`newOwner` (`e2erelay.StartPrivate`, listening on every address so the container reaches it as
`host.docker.internal`), and its MCP client with `e2erelay.MCPClient`. e2e.yml and
`make -C linux check` run it.

## Consequences

relay/cmd/linuxcheck is gone; `relay/e2e/capabilities.json` no longer names it (a change to
`relay/cmd/e2e/` selects every check already).

## Confirmation

`relay/cmd/e2e/harness_test.go` › `TestOnlyE2erelayStartsAPrivateRelay`; e2e.yml's `e2e-linux`
job runs the check on every pull request that changes the relay or the Linux program.

## Retirement proof

A Linux check that needs a relay `e2erelay` can't start.

## Reversal plan

Move `linux.go` back into its own `cmd/` program; the test then names it.
