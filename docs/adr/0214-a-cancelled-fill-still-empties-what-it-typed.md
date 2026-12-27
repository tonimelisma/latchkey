# 0214. A cancelled fill still empties what it typed

- Status: accepted
- Date: 2026-11-29

## Context and problem

The security review of the change that tested sign-in deadlines found that logins_fill's clean-up, the script that empties
every field it typed into (`PageScripts.clearSignIn`, FR-1311), ran in the call's own task. When
the relay cancels a call (its deadline, the connection ending) after the secret was typed into a
Safari tab of Claude's, `ProcessCommands.launch` ends the cancelled task's `osascript` at once, so
the clean-up never reached the page: the password or code stayed in the field, against rule 2 of
`.claude/rules/secrets-and-pages.md`. The answer also said "The field was emptied." when it wasn't,
and named Swift's `CancellationError()` as the press's problem. Requirement: FR-1378.

## Decision drivers

- A secret is emptied right after it is typed, whatever stops the call (rules 2).
- Fail fast, never hang (Constitution II): the clean-up may not hold the call without a limit.
- Say what happened, never more (Constitution X).

## Considered options

### Run the clean-up in a task of its own, waited for at most 10 s (chosen)

- Good: an unstructured `Task` doesn't take the caller's cancellation, so `osascript` runs to the
  end; one helper (`Deadline.shielded`) for both browsers and every clean-up of the fill.
- Bad: a cancelled call answers up to 10 s later than it would have (its answer goes nowhere then).
- Failure modes: Safari doesn't answer within 10 s: the field may keep the secret, and the answer
  (when anyone still reads it) says Latchkey couldn't empty it.

### Ignore cancellation in `OSAScriptRunner` for sign-in scripts

- Bad: a stuck Safari would hold every sign-in call past the relay's deadline; the runner would need
  to know which script holds a secret.

### Empty the field from the page script itself after a timer

- Bad: a page's own scripts could see and stop the timer; the secret would wait in the page longer.

## Decision

`LoginsCapability.fill`'s `clear()` (and `emptied()`, which every early stop calls) runs
`clearSignIn` through `Deadline.shielded(within: .seconds(10))`: a task that doesn't inherit the
call's cancellation, run with `Deadline.first`'s limit, which the call waits for even when it was
cancelled. A press that failed because the call was cancelled empties the field, then rethrows the
cancellation, so `BrowserCapability.run` answers that Latchkey stopped the call; any other failed
press says the field was emptied only when the clean-up answered.

## Consequences

- No path of a fill leaves a typed secret in a Safari tab because the call was cancelled.
- A cancelled fill takes at most 10 s longer to finish its work.

## Confirmation

`macos/Tests/RegressionLoginsBTests.swift` › `RegressionLoginsCancelledTests.aFillCancelledAfterTheTypingStillEmptiesTheField`
(FR-1378): a stand-in `osascript` that ends any script started in a cancelled task, a press that
waits until the call is cancelled, and the clean-up script seen reaching the tab.

## Retirement proof

Show that no cancellation can reach the fill after its typing (for example, the relay no longer
cancels calls), or that clean-up happens in a place a cancelled call can't skip.

## Reversal plan

Call `run(PageScripts.clearSignIn)` directly in `clear()` again; the test then fails, which is the
point of it.
