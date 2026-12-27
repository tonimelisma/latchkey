# 0258. Latchkey uses whichever browser the server has that works, and installs none

- Status: accepted
- Date: 2026-12-26
- Amends: [ADR 0252](0252-the-browser-runs-in-the-linux-program.md), which used the first browser it found

## Context and problem

An owner who turns the browser on needs Chromium or Google Chrome on the server. Should `latchkey browser on`
install a missing one and set up its updates, and what happens when a server has two and the first doesn't
start? The maintainer decided the first question (2026-12-26): Latchkey should not be installing software on
hosts; it checks whichever browser is available and how it works. Serves FR-1710, FR-1713.

## Decision drivers

- Which software a server has, and what updates it, is its owner's to decide.
- `latchkey browser on` and the service never disagree about the browser.

## Considered options

### Check what is there (chosen)

- Good: Latchkey runs no package manager and needs no `sudo` for the browser; a broken Chromium beside a
  working Chrome no longer stops the owner.
- Bad: the owner installs a browser by hand, and on Ubuntu sees to Chrome's updates.
- Failure modes: no browser, or none that starts: the command says so, with each one's error, and changes nothing.

### Install one with the system's packages, and let the automatic updates take Chrome

- Good: one command on Debian and Ubuntu.
- Bad: Latchkey changes the host: packages, a package source of Google's and a rule in apt's settings. Given up by
  the maintainer's decision.

### Save the browser that worked in the settings

- Good: the service needs no choice of its own.
- Bad: a second place that knows it, wrong once the owner removes or repairs a browser.

## Decision

`latchkey browser on` and `latchkey install --browser` start the browsers in `/usr/bin` in a fixed order, `chromium`
and then Google Chrome, until one works, and say which it is and its version. The service starts them in the same order
at the first page. Neither installs, updates or configures anything outside Latchkey's own folders.

## Consequences

- The service keeps the browser it runs until that program's file changes, not when a browser earlier in the order
  appears or is repaired; that one is used from the next start.
- A browser that hangs at its start costs the first page up to 20 seconds before the next one is tried.

## Confirmation

`linux/internal/browser/browser_test.go`, `linux/cmd/latchkey/browser_test.go`, and `go run ./cmd/e2e browser`, where a
Debian server without a browser still has none after `latchkey browser on`.

## Reversal plan

Take the first browser found again in `linux/internal/browser/find.go`.
