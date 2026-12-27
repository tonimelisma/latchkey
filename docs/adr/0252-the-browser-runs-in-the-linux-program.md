# 0252. The browser runs in the Linux program, on the server itself

- Status: accepted
- Date: 2026-12-26
- Supersedes: [ADR 0246](0246-a-browser-container-beside-the-relay.md)
- Amended by: [ADR 0258](0258-latchkey-uses-a-browser-the-server-has-and-installs-none.md) (which of the server's browsers it uses)

## Context and problem

The browser that works while the Mac is off was a container of its own: a second machine in the list, a
second pairing, an image with its own workflow, and a seccomp profile the owner had to save. The maintainer
wants it in the Linux program instead, on the server, with no container (2026-12-26).

## Decision drivers

- One program and one machine per server.
- The passwords go only where the owner agreed that they go.
- Chromium keeps getting its security fixes, and its sandbox stays on.

## Considered options

### In the Linux program, with the Chromium the owner installs (chosen)

- Good: one install, pairing, release and updater; the system updates Chromium as it does everything else.
- Bad: a page that breaks out of Chromium's sandbox has the owner's account, files and `sudo`, no longer
  only a container. The passwords' file lies where the owner's own programs can read it, Claude's Shell
  among them.
- Failure modes: no Chromium, or one that can't start: turning the browser on says so before anything
  changes.

### A Chromium that Latchkey downloads and updates

- Good: the same on every distribution, Ubuntu's snap aside.
- Bad: Latchkey becomes a second package manager for a browser, late with every fix; Ubuntu's AppArmor
  lets a browser make its sandbox only at the places it knows.

### The container (ADR 0246)

- Good: what a hostile page could reach was the container.
- Bad: everything under "Context and problem"; given up by the maintainer's decision.

## Decision

`latchkey browser on` turns it on, `latchkey install --browser` from the start; a server has none until
then. The program uses `chromium` or Google Chrome from the system's packages and never a snap, whose
confinement hides the profile's folder from it. It starts that Chromium once before it changes anything.

A server paired without the browser was approved on a page that said nothing about passwords. So turning
the browser on pairs the server again, on the page that does, and then removes the old pairing. The relay
needs no new way to change what an approval covers.

Files never reads the passwords or the browser's sessions. Shell isn't stopped: it runs as the owner, and
a fence around one file would only look like one.

## Consequences

- The image, its Dockerfile and its workflow are gone; nothing publishes
  `ghcr.io/tonimelisma/latchkey-browser` any more, and a container that still runs gets no updates.
- A container isn't moved over: the browser on the server starts signed out, and the Mac sends its
  passwords by itself.
- After a Chromium update the next page starts the new one, once no page was used for 10 minutes.

## Confirmation

`linux/cmd/latchkey/browser_test.go`, `linux/internal/agent/browser_test.go`,
`linux/internal/browser/browser_test.go`, `linux/internal/files/files_test.go`, and
`go run ./cmd/e2e browser` on a Debian server with systemd.

## Reversal plan

`latchkey browser off` on every server, then remove the setting, the command and
`linux/internal/browser/`.
