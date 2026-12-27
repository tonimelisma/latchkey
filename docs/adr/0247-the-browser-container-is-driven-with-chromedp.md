# 0247. The browser container is driven with chromedp

- Status: accepted; the browser is in the Linux program since [ADR 0252](0252-the-browser-runs-in-the-linux-program.md), with no image
- Date: 2026-12-25

## Context and problem

The Linux program is Go. Something has to drive Chromium for it.

## Decision drivers

- No second runtime in the image.
- Frames of other sites, dialogs, and real mouse and keyboard events.
- One library, no fallback (maintainer, 2026-12-25).

## Considered options

### chromedp (chosen)

- Good: Go, maintained, already used by the relay's tests; talks to Chromium's own protocol through a
  pipe, so everything the protocol has can be used.
- Bad: no ready-made handling of frames in other processes or of waiting; Latchkey has its own.
- Failure modes: a Chromium that changes its protocol; the image's check runs before it is published.

### Playwright

- Good: handles frames and waiting.
- Bad: its Go version lags behind and starts a Node.js program beside it, which would have to be
  shipped and updated too.

## Decision

`linux/internal/browser` uses chromedp and its protocol package, and no other driver.

## Consequences

- The page-reading script is the Mac's, kept in step by hand.

## Confirmation

`linux/internal/browser/browser_test.go`, against a real Chrome.

## Retirement proof

`linux/go.mod` no longer names chromedp.

## Reversal plan

The driver is behind `browser_look` and `browser_act`; another one replaces the package's inside.
