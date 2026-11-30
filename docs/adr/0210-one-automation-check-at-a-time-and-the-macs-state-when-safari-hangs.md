# 0210. One Automation check at a time, and the Mac's state when Safari hangs

- Status: accepted
- Date: 2026-11-29

## Context and problem

Four problem reports of 2026-11-29 (Mac app 0.8.266) said Safari answered nothing for minutes.
macOS's own log on that Mac showed why
([research](../research/2026-11-29-safari-apple-event-wedge.md)):

- The lid had just closed. The Mac was kept awake and unlocked, and no display was on.
- Safari's main thread stopped until the display slept and the Mac locked itself, 10 minutes
  later. A relaunched Safari stopped again within a minute.

Latchkey made it worse:

- Every call waited the Automation check's whole 25 s, though the previous call's check had gone
  unanswered.
- Every one of those checks left a thread blocked in `AEDeterminePermissionToAutomateTarget`,
  which can't be interrupted.
- Nothing Latchkey logged or told Claude said the lid was closed. The relay had the lid in the
  Mac's state, read only on a power change, and never showed it.
- `browser_look tabs` also found Claude's picked tab again with a script in its page, so one tab
  that didn't answer could take the whole list down.

Requirements: FR-493, FR-494, FR-495 ([requirements/browser.md](../requirements/browser.md)),
FR-673 ([requirements/core.md](../requirements/core.md)); Constitution II and X;
[ADR 0209](0209-browser-calls-answer-by-their-own-limit-and-keep-their-steps.md).

## Decision drivers

- Fail fast, never hang (Constitution II), and no unbounded pile-up of blocked threads.
- A tool reports; Claude judges (Constitution X). Say the state as it is (the lid is closed, the
  check has gone unanswered for 62 s), not a guess at the cause.
- Never guess a bug's cause. What Safari's main thread waited on can't be seen from outside, so
  the next occurrence must log enough to decide what to do about the lid.

## Considered options

### One check per app in flight; later calls share it or answer at once (chosen)

- Good:
  - At most one blocked thread per app.
  - After the first call's 25 s, Claude hears at once, with how long, instead of 25 s more per call.
  - The check that finally answers ends the wait by itself, and the log line says when Safari came
    back.
- Bad: a check that is merely slow, past 25 s, makes the next call fail at once instead of waiting
  again. That call would have waited its whole limit anyway.

### Skip the check after one timeout, for a fixed while

- Bad: a guess at how long Safari stays stuck. In the reports it was 2 minutes, 4 minutes, and
  10 minutes. Sharing the real check needs no such number.

### Treat the lid closed with no display on like a locked Mac (FR-430: Claude's pages stay in Latchkey's own browser, and the owner's tabs aren't asked)

- Good: no Apple Event at all to a Safari that won't answer.
- Bad, for now: one evening's log is the only evidence, and in it a relaunched Safari answered for
  a minute with the lid closed. Whether an external display changes it is unknown. The new log
  line shows it on the next occurrence. Kept as a follow-up ([#21](https://github.com/tonimelisma/latchkey/issues/21)).

### Sample Safari's main thread when the check hangs

- Bad: `sample` on another app's process from Latchkey is unverified, would touch the owner's
  Safari, and `spindump` needs root (`.claude/rules/macos.md`: real Apple Mac APIs and prompts
  only).

## Decision

- `AutomationChecks` (`App/AutomationChecks.swift`) keeps the one check in flight per app.
  - A call shares it and waits until the check is the script's limit old.
  - After that, a call is answered at once: `Unanswered.earlier`, and `after` is the check's age.
  - The check's own end clears it, and a check that took over 3 s is logged with its time.
- At a hung check, or at a Safari script that ran out of time, Latchkey's log line ends with the
  Mac's state (`MacConditions`):
  - the lid, displays on of those connected, locked, memory pressure (`kern.memorystatus_vm_pressure_level`),
  - and the app's process and how long it has run.
  - Only Latchkey's own words and numbers.
- The answer to Claude says "The Mac's lid is closed" when it is (`Unanswered.lidClosed`).
- `SafariBrowser.listTabs` finds Claude's tab again within 5 s (`relocateLimit`); otherwise the
  list comes back with no tab marked as Claude's. A finding that answers late changes nothing,
  and the mark needs the list's window to have as many tabs as the finding saw (security review
  2026-11-29).
- The Mac reads the lid with every state it sends (each heartbeat, about every 15 s) and logs each
  change. The relay's state line says "lid closed", and a report's machine has `lid`.

## Consequences

- With Safari stopped, the first call still waits 25 s. Every call after it answers at once until
  Safari answers again.
- The next wedge's log line says whether the lid was closed and whether any display was on, which
  is what deciding the follow-up needs.
- A report's machine gains `lid` ([contract](../design/contracts/feedback-intake.md)).
