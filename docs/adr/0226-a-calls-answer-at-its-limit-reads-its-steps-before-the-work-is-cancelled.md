# 0226. A call's answer at its limit reads its steps before the work is cancelled

- Status: accepted
- Date: 2026-11-30

## Context and problem

FR-491 says a browser call stopped at its 27 s limit names the step that was still running.
`BrowserCapability.bounded` waits in `Deadline.first`, which at the limit resumes the caller and
then cancels the work. The caller read the steps only once it ran again, while the cancelled
work ran on another thread: work that ends the moment it is cancelled (Safari's script, a sleep)
ended its steps first, and the answer said only "Latchkey stopped this call after 27 seconds"
with no step. Issue [#46](https://github.com/tonimelisma/latchkey/issues/46): the test
`aClickThatHangsIsAnsweredByTheLimitAndMayHaveHappened` failed so on a loaded Mac; a test that
repeats it fails within 10 runs. ADR [0209](0209-browser-calls-answer-by-their-own-limit-and-keep-their-steps.md)
set the behavior; this decides how it holds.

## Decision drivers

- What Claude is told must be true and complete whatever the machine's load.
- One owner per fact: the moment the call gives up is `Deadline.first`'s.
- The acting gate (FR-491, commit review 2026-11-29) still closes before the answer is made.

## Considered options

### `Deadline.first` runs a `givingUp` hook before it cancels the work (chosen)

- Good: the steps, the acting gate and the "answered late" mark are taken at the one moment the
  call stops waiting, in the order the answer needs, for the limit and for a cancelled caller
  alike. One optional parameter; every other caller is unchanged.
- Bad: the hook runs on the limit's task or in the cancellation handler, so it must be quick
  and must not block (it takes two locks).

### Mark steps "cancelled" instead of ended when the call's limit cancels them

- Bad: a step would need to know why it was cancelled; the steps' times would no longer be what
  happened.

### Wait for the work to unwind, then read the steps

- Bad: the answer would wait for work that may never come back (WebKit's input ignores
  cancellation), against Constitution II.

## Decision

`Deadline.first(within:clock:givingUp:_:)` calls `givingUp` once, only when the caller is the
one to stop waiting, before it resumes the caller and cancels the work. `bounded` marks the call
late, closes it to acting steps and reads the running steps in that hook, and builds its answer
from what it read.

## Consequences

- The answer at the limit names the step that was running whatever the load;
  `LimitNamesTheRunningStepTests` checks it 200 times in a row with work that ends when cancelled.
- The "ended after Latchkey had answered it" log line is now kept for work that finished just
  after the limit too.
