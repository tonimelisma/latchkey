# 0218. One tab survey per action, and no wait before a click's comparison

- Status: accepted
- Date: 2026-11-29

## Context and problem

Issue #17: actions in an owner's Safari tab took 5 to 8 s each in the sandbox Mac (15 to 23 s on
a real Mac). Measured with the per-call steps (FR-492) by the new sandbox check
`safari-owner-tab-times` (five reads, clicks and scrolls of an owner's tab, main 24fedef plus the
check):

| Action | Median | Slowest |
|---|---|---|
| read | 3.31 s | 4.08 s |
| click | 8.82 s | 9.93 s |
| scroll | 4.20 s | 4.65 s |

A click's 7.8 s: "waiting for the page's own work" 2.3 s and reading the page 0.2 s *before*
the click (the page the answer is compared with, to say nothing changed); a page stamp 0.3 s;
the click script 1.0 s (its wait for the page's note of where it goes); "waiting for the page to
load" 1.6 s; "waiting for the page's own work" 2.2 s again; the read 0.3 s. Every script (about a
dozen per click: the stamps of the load wait and the samples of the work wait included) began
with its own tab survey, a second `osascript` and Apple Event round, about 0.1 s each in the
copy.

Requirements: FR-492a ([requirements/browser.md](../requirements/browser.md)); FR-429 (the tab is
checked before each script acts); Constitution II.

## Decision drivers

- Never act in a tab that isn't Claude's (FR-429): each script already checks, in the same
  AppleScript, that the tab at its place is Claude's (its mark, or an address Claude's own
  navigation is loading) and refuses otherwise ("tabs changed", then Latchkey surveys again).
- Keep what the waits are for: after an action, the answer shows the page once it stopped
  changing (Gmail drew nothing at "finished loading", 2026-11-16).
- Measure before and after (CLAUDE.md).

## Considered options

### Reuse the action's survey until Claude's action ran, and read the comparison page without waiting (chosen)

- One survey finds the tab for an action's scripts, kept until the action's acting script ran
  (the page may then have moved on), the tab moved or a script failed, a new action began, any script that may act ran, or
  2 s passed (short: the navigation allowance and a duplicated tab, security review). The scripts' own check is unchanged, so a tab that moved in between is still left
  alone and found again.
- The page a click's answer is compared with is read as it is (`current()`, both browsers): a
  page still changing then reads as changed, so the cost is at most a missed "nothing changed"
  note, never a wrong one.
- Good: no change to what is checked before acting; the click's first 2.3 s go.
- Bad: a page that opens its own dialog between two scripts of one action (not after Claude's
  action, which surveys again) is found by the next script's time limit instead of by the survey.

### Fold the survey into each `do JavaScript` script

- Good: one Apple Event round per script.
- Bad: a large rewrite of the two most security-reviewed AppleScripts for 0.1 s each; the
  survey's bookkeeping (why a tab was lost, its neighbours' fingerprint) would move into them.

### Shorten the wait for the page's own work after the action

- Bad: that wait is what makes the answer the page as it ended up; not cut without a measured
  case where it isn't needed.

## Decision

`SafariBrowser.surveyed` holds the action's last survey (`javaScriptInTab`), cleared in
`beginAction`, `forget`, after an acting script, on a failed script or a moved tab, after any script that may act (`call`), and after 2 s; a survey that began before the cache was cleared is not kept (a generation count).
`SafariBrowser.current()` and `LockedBrowser.current()` read the page with no wait;
`browser_click` compares with it.

## Consequences

In the same sandbox check after the change:

| Action | Median before | Median after | Slowest after |
|---|---|---|---|
| read | 3.31 s | 2.84 s | 3.99 s |
| click | 8.82 s | 5.46 s | 5.88 s |
| scroll | 4.20 s | 2.94 s | 3.17 s |

A click is now about 5.3 s: the page stamp, the click script's own 0.8 to 1 s, the load wait's
1.5 s floor, the work wait's 1.6 to 2.1 s, and the read. What remains is those two waits after
the action.

## Confirmation

`BrowserOwnerTabTests.aCallSurveysTheTabsOnceBeforeItsActionAndOnceAfter` (10 surveys for one
click before, at most 2 after); the sandbox check `safari-owner-tab-times`.

## Retirement proof

Safari answers scripts in a tab named by a stable identifier, so no survey is needed at all.

## Reversal plan

Remove `surveyed` (every script surveys again) and `current()` (the click compares with `read`).
