# Commands

The commands beyond CLAUDE.md's "Commands".

Checks and releases ([ADR 0256](adr/0256-checks-and-releases-run-on-the-developers-mac.md)), from the
repository's folder:
- `script/setup-hooks`: once per clone, the push hook (`script/stage start` does it)
- `script/ci [part…]`: what the commit still needs; `script/ci check [commit]`, `script/ci parts`. Each
  part's log is in the clone's git folder, `latchkey-ci/`
- `script/release [--plan] [commit]`: release what changed on main; run it again to finish one that broke off
- `script/with-docker <command>`: run a command that needs Docker; on a Mac without a running Docker it
  starts Colima for it, then deletes stale images and stops it (`brew install colima docker docker-buildx`)

Relay (run in `relay/`):
- `make test`: all tests, with the race detector (includes a headless-Chrome test; skipped if
  Chrome is missing)
- `make test-short`: the same without the browser test
- `make lint`: golangci-lint (pinned in the Makefile) with gofumpt; must report 0 issues
- `make fmt`: format
- `make run`: run locally with development defaults (data in relay/.data/, ignored by git)
- `make security`: every security check (known vulnerabilities, committed secrets, Semgrep,
  ShellCheck, tidy modules)
- `make script-tests`: tests of the repository scripts (no server, no network)

End to end (spec 015; `relay/cmd/e2e`, run in `relay/`):
- `make -C relay e2e`: the end-to-end checks the change (since `BASE`, default origin/main;
  `BASE=` for every check) selects, from `e2e/capabilities.json`, the same command `script/ci`
  runs; `RUNNER=mac DERIVED_DATA=<dir>` runs the Mac app's checks, on a Mac made for it only
- `go run ./cmd/e2e pick -base <ref>` (or `-files a,b`): which checks the changed files select,
  without running them
- `go run ./cmd/e2e relay`: the relay's own tools through a private relay and a pretend Mac
  (headless Chrome)
- `go run ./cmd/e2e browser`: the browser of the real Linux program, on a Debian server with systemd in
  Docker, through a private relay (Docker must run; `-open <a,b>` also opens those addresses and prints
  what the AI would see)
- `go run ./cmd/e2e linux`: the real Linux program installed in a Debian container with systemd
  through a private relay (Docker must run; `-claude` adds Claude Code, `-keep` leaves the
  container running)
- `go run ./cmd/e2e mac -checks core,files,shell,browser`: the Mac app's real
  tools (the Swift host test `E2EHostTests`) through a private relay; meant for a Mac made
  for it (it uses that Mac's home folder, shell and Downloads)

Hosted relay: new versions ship after a merge (`script/release` publishes the image and signs it with
the release vault's key; hosts that verify the signature pull it). The hosted
relay's server and its deployment are documented in the maintainer's private operations repository
(CLAUDE.md, "Production").
Operator commands run inside the relay's container: `docker exec latchkey-relay /relay account
list | account suspend <email> [reason] | account unsuspend <email> | account delete <email> |
block <email> [reason] | unblock <email> | block list | trace export <email> <reason> [--from
YYYY-MM-DD] [--to YYYY-MM-DD]`; `relay reset-keys --confirm` (relay
stopped) deletes the stored keys when the key file is lost. Any other argument prints the list
and exits 2; no arguments starts the server.

Mac app (run in `macos/`; `project.yml` is the source, the `.xcodeproj` is generated):
- `make test`: unit and contract tests (Swift Testing); exit code is the result
- `make lint` / `make fmt`: swift-format
- `make build` / `make run`: build, or build and open the app
- `make dmg`: the installable disk image, `build/Latchkey-<version>.dmg`, for a commit that
  already has its release tag (`macos/scripts/release.sh` gives one)
- `make install`: the newest release tag, built, installed into /Applications and started; the
  Mac's updater (`macos/scripts/auto-update.sh`, a launchd agent set up by
  `macos/scripts/updater-setup.sh`)
  runs it by itself for every new tag
- Signing: copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and set your team ID

Linux server program (run in `linux/`, its own Go module; spec 010):
- `make test` / `make lint`: tests that run anywhere (Linux-only ones skip), golangci-lint
- `make test-linux`: every test on Debian with systemd in Docker (Docker must run)
- `make check`: end to end: private relay, pretend Mac, the program installed by install.sh in a
  Debian container, a real MCP client (`go run ./cmd/e2e linux` in `relay/`)
- `make release`: what `script/release` runs for this program: build, sign (`SERVER_SIGNING_KEY`, or read
  from Key Vault with `az login`), tag the commit (must be origin/main) `linux-<next number>`, publish
  it there and check what was published

Screen states: the hand-run kit (`state-check`) was retired 2026-11-26 (spec 016). What covers
each case: `docs/regression-coverage.md`; what only a person at a real Mac can run (locked, lid
closed, real accounts): `docs/screen-states.md`, "the requester's conditions".
