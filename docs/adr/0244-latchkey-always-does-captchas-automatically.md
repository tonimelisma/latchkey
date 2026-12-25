# 0244. Latchkey always does CAPTCHAs automatically

- Status: accepted
- Date: 2026-12-25
- Decided by: the maintainer

## Context and problem

Sites show CAPTCHAs and other checks that the person is human (a "verify you are human" box, a
picture puzzle, a challenge page) in the middle of work the user asked Claude to do: eBay's and
Amazon's sign-in (issues #26, #27), sites behind Cloudflare. The user is often away from the Mac,
so a check left for them stops the work.

## Decision

Latchkey always does CAPTCHAs automatically, because that is what the user wants. A check is part
of the page the user asked Claude to use: it is never a reason to stop, to hand the step to the
user, or to close a bug. A site whose check Latchkey doesn't get through is a bug in Latchkey, open
until it is fixed.

## Considered options

- **Do them automatically (chosen).** The user's work goes on while they are away.
- **Leave them to the user.** Rejected by the maintainer: it stops the work the user asked for.

## What is built

- The answer names the check a page shows (FR-499), and its controls in Latchkey's own browser
  take clicks, typing, choosing and scrolling like any others (FR-499a), so a check that a click
  passes, such as Cloudflare's box, can be passed ([ADR 0211](0211-other-sites-frames-in-latchkeys-own-browser.md)).
- Not built: anything that does a check without Claude naming the control, and picture or puzzle
  CAPTCHAs. How to build it is open, including how it fits Constitution X (a tool takes no step
  Claude didn't name).

## Confirmation

`macos/Tests/HumanCheckTests.swift` and `macos/Tests/RegressionOtherSiteFrameActionsTests.swift`
for what is built.

## Reversal plan

A new decision by the maintainer.
