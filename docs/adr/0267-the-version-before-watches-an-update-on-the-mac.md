# 0267: The version before watches an update on the Mac

- **Status**: Accepted
- **Date**: 2026-12-27

## Context

The Mac app installs its updates unattended. One that crashes at its start, or can't connect, would leave the Mac out of reach
until its owner sits down at it. A Linux server already goes back (FR-1026): systemd starts the new version again and it counts its
own starts. macOS starts no crashed menu bar app again, so on the Mac nobody would count.

## Decision

Just before Sparkle installs an idle-time update, the app copies itself to `Application Support/Latchkey/Update/<build>/Latchkey.previous`
(a clone, so it takes no time and no space) and starts that copy with `--watch-update`, as a process without window, menu or
connection, in a session of its own so that it outlives the app. The copy looks every 5 seconds (`UpdateWatch.swift`):

- The new version writes into `update.json` that the relay took its connection: the copy deletes itself and ends.
- The new version isn't running: it is started, up to 3 times, then undone.
- It runs without a connection for 3 minutes in which the relay took the watcher's own WebSocket at every try (every 20 seconds, up to
  the relay's first message, before any sign-in): it is undone. A plain page of the relay's isn't enough: a network that lets only pages
  through stops every version.
- The new version was never put in place and nothing runs for 2 minutes: the app is started again.
- The Owner is logged out: nothing is judged.
- Neither network nor relay: it waits, up to a day of time awake.

Undoing replaces the app in one step with the copy, after checking its signature against the running copy's own team, starts it, and
leaves the build number in `update.json`; `shouldProceedWithUpdate` refuses that build.

The copy lies where any program of the owner's can write, and a program started by the app gets the app's permissions: so the watcher is
started stopped, macOS is asked whether that process is Latchkey, signed by the same team, and only then does it run.

Each update has a folder and a lock of its own, so there is one watcher for it, and one left from an earlier update ends. The new version
starts the watcher again after a restart of the Mac. A quit by the Owner counts as "it works"; one by a logout, a restart or a signal
doesn't.

## Alternatives

- **The new version counts its own starts**, as on Linux: nothing starts it again after a crash, and a crash before its code runs
  counts nothing.
- **The keep-awake helper watches**: it runs as root, and would get the right to replace programs.
- **A launchd job of its own**: another background item for the owner to approve.

## Consequences

- A new version that crashes at its start right after a restart of the Mac, before it was judged, isn't undone: nothing starts the watcher.
- An update installed because the owner quit the app or pressed Check for Updates and installed it in Sparkle's window isn't watched: its
  owner is there.
- The first update to be watched is the one after the release that brings this.
- What the bad version changed in Latchkey's stored data stays; a release must keep that readable for the version before it.
