# 0267: The version before watches an update on the Mac

- **Status**: Accepted
- **Date**: 2026-12-27

## Context

The Mac app installs its updates unattended. One that crashes at its start, or can't connect, would leave the Mac out of reach
until its owner sits down at it. A Linux server already goes back (FR-1026): systemd starts the new version again and it counts its
own starts. macOS starts no crashed menu bar app again, so on the Mac nobody would count.

## Decision

Just before Sparkle installs an idle-time update, the app copies itself to `Application Support/Latchkey/Update/Latchkey.previous`
(a clone, so it takes no time and no space) and starts that copy with `--watch-update`, as a process without window, menu or
connection, in a session of its own so that it outlives the app. The copy looks every 5 seconds (`UpdateWatch.swift`):

- The new version writes into `update.json` that the relay took its connection: the copy deletes itself and ends.
- The new version isn't running: it is started, up to 3 times, then undone.
- It runs without a connection for 3 minutes in which the relay's `/healthz` answered every look: it is undone.
- Neither network nor relay: it waits, up to a day of time awake.

Undoing replaces the app in one step with the copy, after checking its signature against the running copy's own team, starts it, and
leaves the build number in `update.json`; `shouldProceedWithUpdate` refuses that build.

## Alternatives

- **The new version counts its own starts**, as on Linux: nothing starts it again after a crash, and a crash before its code runs
  counts nothing.
- **The keep-awake helper watches**: it runs as root, and would get the right to replace programs.
- **A launchd job of its own**: another background item for the owner to approve.

## Consequences

- An update installed because the owner quit the app or pressed Check for Updates and installed it in Sparkle's window isn't watched: its
  owner is there.
- The first update to be watched is the one after the release that brings this.
- What the bad version changed in Latchkey's stored data stays; a release must keep that readable for the version before it.
