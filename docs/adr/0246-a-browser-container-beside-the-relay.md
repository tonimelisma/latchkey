# 0246. A browser container that can run beside the relay

- Status: superseded by [ADR 0252](0252-the-browser-runs-in-the-linux-program.md)
- Date: 2026-12-25

## Context and problem

Claude's browser is in the Mac app: with the Mac off there is none. On 2026-10-31 the browser was left
out of the Linux program's scope. The maintainer now wants one on the computer that runs the relay.

## Decision drivers

- It works with the Mac off.
- The smallest thing that does it.
- Web pages are hostile: one that breaks out of the browser must not reach the computer's owner.

## Considered options

### One container with the Linux program and Chromium (chosen)

- Good: a machine like any other to the relay; nothing to install on the computer but the image; what
  a page could reach is the container.
- Bad: it needs its own seccomp profile for Chromium's sandbox.
- Failure modes: a page that breaks Chromium's sandbox has what is in the container, its signed-in
  sessions among it. It has no way to the computer's files.

### A browser in the Linux program on any server

- Bad: the owner's account, files and `sudo` are behind the same sandbox; Chromium's many libraries
  become the owner's to install.

### The browser in the relay

- Bad: the relay would run web pages beside every account's data, and would no longer be one Go binary.

## Decision

linux/browser/Dockerfile builds a container that runs `latchkey browser`: the browser on, Shell and
Files off. Servers set up with `install.sh` still have no browser.

## Consequences

- `docs/requirements/multi-host.md` no longer rules out a browser on Linux.
- The image is built every week, since Chromium's fixes come more often than Latchkey's changes.

## Confirmation

`TestTheContainerOffersOnlyTheBrowser`; `e2e browser` checks the tool list and the sandbox.

## Retirement proof

The machine runs no container of this image, and browser-image.yml is gone.

## Reversal plan

Remove linux/browser/, `linux/internal/browser/`, the command and the workflow.
