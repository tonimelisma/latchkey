# 0203. Browser calls answer by their own limit and keep their steps

- Status: accepted
- Date: 2026-11-29

## Context and problem

Two problem reports of 2026-11-28 (Mac app 0.8.266, Mac unlocked) showed browser calls whose
answers weren't true and whose time nobody could account for:

- `OSAScriptRunner` threw one error, `ScriptError.timedOut`, for three things: macOS's
  Automation check (`AEDeterminePermissionToAutomateTarget`) not answering within the script's
  25 s, `osascript` running past what was left of them, and AppleScript error -1712. The browser
  turned all three into "Safari didn't answer within 25 seconds (it answered the quick check
  first, so the page was busy)". In real use the Automation check was the one that hung: the
  script never ran, and Claude was told the page was busy. Owner-tab calls said "within 10
  seconds" and took 20 s (the tab check's AppleScript `with timeout` is per tab and per script,
  not per call).
- A click in Claude's Safari tab ran 30,035 ms on the Mac; the relay gave up at 30 s and
  cancelled it, and the answer kept in the activity log was "Safari reported a problem: …
  Swift.CancellationError", though the click had happened. A `browser_look url` in Latchkey's own
  browser took 31.6 s and succeeded after the relay had answered Claude, so a page was left open
  that Claude never heard of.
- The machine's part of both reports had no line saying which step took the time: the Mac's log
  was nearly all cookie lines, and the relay's durations matched the Mac's.

Requirements: FR-490, FR-491, FR-492 ([requirements/browser.md](../requirements/browser.md));
Constitution II; [ADR 0004](0004-deadlines.md).

## Decision drivers

- Fail fast, never hang (Constitution II): the relay waits 30 s, so the Mac must answer before.
- A tool reports; Claude judges (Constitution X): the answer says what ran and what may have
  happened, from what Latchkey itself knows, never from a page's answer
  (`.claude/rules/secrets-and-pages.md` 1).
- Never guess a bug's cause: the instrumentation comes first.
- Store the minimum (Constitution VI): step names are Latchkey's own words, never a page's text,
  an address or anything typed.

## Considered options

### One limit per call around browser_look and browser_act, and a step list per call (chosen)

- Good: one place bounds every browser path, Safari's and Latchkey's own browser alike, however
  many scripts a call runs; the step that was running and whether an acting step had begun are
  known exactly when the limit comes.
- Bad: each step a call takes adds a small record; a polling wait (a page load, a script's
  result) is folded into one step so it doesn't add dozens.

### Give each script only what is left of the call's 30 s

- Good: no new wrapper.
- Bad: Latchkey's own browser runs no scripts through `osascript`, so its paths would still have
  no limit; nothing would say which step was running or whether the action may have run.

### Raise the browser tools' deadline to 60 s (the relay allows it)

- Bad: Claude's apps wait longer for a call that is already wedged; the hang is in Safari and
  more time doesn't make it answer. Doesn't explain where the time goes.

## Decision

- `ScriptError.timedOut` carries which step didn't answer (`Unanswered.Step`: the Automation
  check, the script, or an Apple Event, -1712) and how long Latchkey had waited. The browser,
  Messages and Notes answer each with its own sentence and the real time; the owner's tab check
  says how long the call waited in all (FR-490).
- `BrowserCapability.bounded` runs browser_look and browser_act within 27 s (`CallLimit`) of the
  call's arrival, 3 s under the relay's 30 for the answer's way back. The call's clock starts in
  `RunningCalls.start`, as the call arrives, so the wait for the app's main thread counts too (the
  first sandbox run had the limit fire at 28.8 s of the call, and the relay gave up at 30); a
  "reached the app" step notes that moment. At the limit the call's task is cancelled
  (`osascript` ends at once, and `Deadline.first` now ends on cancellation, so the Automation
  check no longer holds a cancelled call's turn), and Claude is told the step chain that was
  running and for how long, and either that the action may already have happened (a step marked
  `acts` had started: the `do JavaScript` of a click, typing, keys, a script; a tab opened or
  loaded; a page loading in Latchkey's own browser) or that nothing was done; for browser_look
  url, the page's name, which stays open (FR-491). Whether an acting step had started is read in
  the same locked step that closes the call to acting steps (`CallSteps.closeActing`): the
  cancelled work can't start one after Claude was told nothing was done, as Latchkey's own
  browser's real input doesn't check cancellation. A cancellation is answered as Latchkey's stop,
  never as Safari's problem; `osascript` ended by a cancellation is a `CancellationError`, not a
  failure.
- `CallSteps` (a task-local list, set by `AppModel.handle` around every call) records each step's
  name, start, time, `acts`, and outcome. It is sealed into the call's activity entry
  (`Activity.steps`), sent with the call in a problem report's machine part (`CallCopy.steps`),
  and, for a browser call over 5 s, at its limit, or ending after it, written as one line of the
  browser log, which latchkey_log shows (FR-492).

## Consequences

- Claude gets a true answer before the relay's limit, and knows whether to read the page before
  repeating an action.
- A problem report says where a slow call's time went, step by step.
- The sandbox Mac's `safari-claudes-tab-while-browsing` and `safari-relaunch` checks reproduce the
  two reports' conditions in the virtual Mac and print each slow call's steps.

## Confirmation

`macos/Tests/BrowserCallDeadlineTests.swift` (FR-490, FR-491, FR-492) and
`CallStepsRecordTests.stepsTravelWithTheCallInAReportPart` (FR-492); the sandbox checks above and
`safari-busy-tab` (the owner's tab check says how long Latchkey waited).

## Retirement proof

The relay's deadline for browser calls changes (then `CallLimit.limit` follows it), or Safari's
scripting gets a bounded API that answers which step is waiting by itself.

## Reversal plan

Remove `bounded` from the two tools' handlers and `CallSteps.step` from the call sites; the
`Unanswered` payload can stay, as it only makes answers more precise.
