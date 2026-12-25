# 0244. A human check's controls work like any others

- Status: accepted
- Date: 2026-12-24
- Supersedes: [ADR 0217](0217-a-check-that-the-person-is-human-is-left-to-the-person.md), and
  restores [ADR 0211](0211-other-sites-frames-in-latchkeys-own-browser.md) for such frames

## Context and problem

ADR 0217 said Latchkey never does, solves or gets around a check that the person is human, made
Latchkey refuse every action inside such a check's frame, and put the ban in CLAUDE.md. It was
written as "decided" without saying by whom. The coding agent that did the work decided it: the
maintainer was never asked, and had said on 2026-11-24 that there is no "bot protection", only bugs
in Latchkey. An agent may decline a piece of work; that is no product decision. The maintainer
had it undone on 2026-12-24.

It also closed issues #26 (eBay) and #27 (Amazon) without finding their cause, and blocked the
click on Cloudflare's check that ADR 0211 had just made work.

Requirements: FR-499, FR-499a ([requirements/browser.md](../requirements/browser.md));
Constitution X (a tool reports; Claude judges).

## Considered options

### Name the check, and act on its controls when Claude names them (chosen)

- Good: one rule for every control in another site's frame; Claude learns why the page doesn't
  move on, and it and the person decide what to do.
- Bad: a click on a check may not be enough (some then show a puzzle); the answer shows the page
  as it then is.

### Keep refusing (ADR 0217)

- Bad: the tool decides what a page means and overrides what Claude and the person asked for; the
  sites behind such a check stay unusable while the owner is away.

### Remove the recognition too

- Bad: Claude again isn't told why a sign-in stalls, which was the useful half of ADR 0217.

## Decision

- `LockedBrowser.refuseInHumanCheck` and `HumanCheck.refusal` are gone. Click, hover, typing,
  keys, choosing, scrolling and files in a check's frame follow the rules of any other site's
  frame (FR-497, FR-498, FR-499b).
- `HumanCheck.note` says which check the page shows, that any of its controls listed work like the
  others (in a Safari tab, another site's frame isn't read, so often none is), that the page may go on by itself, and that the person can also do it in their own browser.
- A saved sign-in still goes only into a frame of the saved site (spec 013 FR-1379), which a
  check's frame at another site isn't.
- CLAUDE.md has no exception for such checks: a site that doesn't work through Latchkey is a bug.

## Consequences

- Cloudflare's "Verify you are human" can be clicked in Latchkey's own browser again.
- Issues #26 and #27 are open again: their cause isn't known.

## Confirmation

`macos/Tests/HumanCheckTests.swift` (a check in a closed shadow root is named, and a click ticks
its box) and `macos/Tests/RegressionOtherSiteFrameActionsTests.swift` (choosing and scrolling in
such a frame).

## Retirement proof

Sites stop showing such checks.

## Reversal plan

A new decision by the maintainer, recorded here with who made it.
