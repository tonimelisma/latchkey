# 0217. Answers with the lid closed are logged, and the routing waits for one run

- Status: accepted
- Date: 2026-11-29

## Context and problem

[ADR 0210](0210-one-automation-check-at-a-time-and-the-macs-state-when-safari-hangs.md) left open
whether Latchkey should treat "lid closed and no display on" like a locked Mac (FR-430: Claude's
pages stay in Latchkey's own browser, the Owner's tabs aren't asked), because one evening's log
was the only evidence ([research](../research/2026-11-29-safari-apple-event-wedge.md), issue
[#21](https://github.com/tonimelisma/latchkey/issues/21)). FR-494 logs the Mac's state when
Safari doesn't answer, but nothing is logged when it does: a run with the lid closed showed the
failures only, so it couldn't tell "Safari stops every time the lid closes" from "Safari stopped
once". Requirements: FR-494a, FR-494, FR-430 ([requirements/browser.md](../requirements/browser.md)).

## Decision drivers

- Never guess a bug's cause: the next run must be enough to decide (CLAUDE.md, the
  instrumentation flywheel).
- Never disturb the Owner: no probe of Safari that Claude didn't ask for.
- Store the minimum, log no noise: nothing more while the lid is open.

## Considered options

### Log each answer while the lid is closed, with the Mac's state (chosen)

- Good: every script Claude's calls send with the lid closed leaves a line, answered or not,
  with the lid, the displays on and the lock, so one run with and without an external display
  decides. One registry read per script when the lid is open; nothing logged then.
- Bad: with the lid closed, one line per script to any app. Bounded by Claude's own calls.

### A switch that routes "lid closed and no display on" like a locked Mac, off by default

- Bad: a behavior nobody has decided, shipped before the evidence; and it answers nothing the
  log lines don't. Once decided, the routing is a change to the one predicate the locked routing
  already asks (`OwnPages.isLocked`, `SafariBrowser`'s `isLocked`).

### Probe Safari on a timer while the lid is closed

- Bad: Apple Events nobody asked for, to a Safari that may hang on them, each leaving a blocked
  thread (ADR 0210).

## Decision

FR-494a. The routing decision is made from one run by this rule, written in issue #21:

- With the lid closed and no display on, Safari stops answering at some point within 10 minutes
  (a "didn't answer" line with "lid closed; 0 of N displays on; unlocked") while with an external
  display on every script is answered: treat "lid closed and no display on" like a locked Mac.
- Safari stops answering with the lid closed whether or not an external display is on: treat
  "lid closed" like a locked Mac.
- Safari answers every script in both runs: no routing change; FR-493 keeps a hang cheap, and #21
  is closed with the run's lines.

## Confirmation

`SafariWedgeTests.withTheLidClosedEachAnswerIsLoggedWithTheMacsState` (FR-494a).

## Retirement proof

Retire when the routing decision is made and its own ADR records it; the lines can stay as
FR-494's counterpart.

## Reversal plan

Remove `OSAScriptRunner.answered` and FR-494a together.
