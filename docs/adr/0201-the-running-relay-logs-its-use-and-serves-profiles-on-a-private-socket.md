# 0201. The running relay logs its use hourly and serves profiles on a private socket

- Status: accepted
- Date: 2026-11-29

## Context and problem

On 2026-11-29 the hosted relay kept a CPU core busy for hours while idle, and its log showed
nothing. Finding why took `perf` on the host and a byte-identical rebuild of the stripped release
binary to name the hot function (the report sender's proof of work). Nothing in the relay said how
much CPU it used, and a stripped binary in a distroless image can't be profiled from inside.
Requirements: FR-218, FR-219 ([requirements/core.md](../requirements/core.md)).

## Decision drivers

- A problem like this one shows in the relay's own log, without anyone looking for it.
- The hot path can be found in minutes on the relay's server, with the relay still running.
- Nothing new is reachable from outside the server (Constitution I's spirit for the relay: the
  public port serves only what Claude, the Mac and the Owner's browser need).
- Works for a self-hosted relay as it is (one binary, one data folder), and in the image (no shell).

## Considered options

### An hourly stats line only

- Good: no new surface; shows the symptom.
- Bad: says that CPU is used, not where.

### Profiles only (on demand)

- Good: finds the hot path.
- Bad: nobody profiles a relay they don't know is busy.

### Both (chosen by the maintainer, 2026-11-29)

- Good: the log shows the problem; a command finds its cause.
- Failure modes: the socket can't be made (a read-only or odd data folder): the relay logs "no
  profile socket" and runs without it.

### Profiles on a loopback TCP port, or Go's `net/http/pprof`

- Bad: a loopback port is open to every user of a self-hosted server and can collide with other
  programs; importing `net/http/pprof` registers handlers on Go's default mux as a side effect,
  one mistake away from the public port.

## Decision

Both. `relay/internal/diag`:
- `LogStats`: every hour (`StatsEvery`), one `relay stats` line: `cpu_ms` and `cpu_pct` (of one
  core) for the hour, `cpu_total_s`, `goroutines`, `heap_bytes` (live heap objects), `go_bytes`
  (everything Go has mapped), `machines` (connected).
- `ServeProfiles`: a Unix socket at `DATA_DIR/diag/profile.sock`; the `diag` folder is made 0700
  before the socket exists and the socket is 0600, so only the relay's user can connect; a socket
  left by a killed relay is replaced; it is removed when the relay stops. It serves `cpu` (pprof,
  1 to 300 s, one at a time), `heap` (pprof) and `goroutines` (text, every stack) with
  `runtime/pprof` directly.
- `relay profile cpu [seconds] | heap | goroutines` (a subcommand, like the operator's commands,
  ADR 0015) fetches one to standard output with a deadline, and never opens the database:
  `docker exec latchkey-relay /relay profile cpu 30 > cpu.pprof`, then
  `go tool pprof -top cpu.pprof`.

## Consequences

- An idle relay's log gains 24 lines a day.
- The data folder holds one more folder, `diag/`, with nothing stored in it but the socket.
- A goroutine dump shows function arguments as raw words and a heap profile shows allocation
  sites and sizes, never stored data; both stay on the relay's server unless its operator moves
  them.

## Confirmation

`relay/internal/diag/diag_test.go` (FR-218, FR-219: the line's fields; the socket's modes,
profiles, a stale socket, no relay running) and `relay/cmd/relay/profile_test.go` (FR-219: the
command's exits and output).

## Retirement proof

The relay exports the same numbers to a monitoring system its operators use, and profiles are
reachable there with the same restriction to the relay's own server.

## Reversal plan

Remove the two `go diag.…` lines in `relay/cmd/relay/main.go`, the `profile` command, and the
package; nothing else depends on them.
