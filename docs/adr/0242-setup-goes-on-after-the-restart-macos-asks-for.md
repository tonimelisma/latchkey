# 0242. Setup goes on after the restart macOS asks for, and a development build never starts at login

- Status: accepted
- Date: 2026-12-19

## Context and problem

After a restart of the maintainer's Mac, a Latchkey setup window asked for every permission again.
macOS's log showed two apps started at login: the installed one, which logged "Setup is finished"
with every approval allowed, and a Debug build in Xcode's build folder ("Latchkey Dev", version
0.0.0, not paired). The Debug build had registered itself to start at login at its first launch
weeks earlier (FR-076), is its own app to macOS (its own permissions and helper), and called itself
"Latchkey" in its window title and menu. The maintainer took it for the installed app and went
through its setup, which left a second set of entries in System Settings and a second machine on
the account.

The same run showed setup's own gap. macOS quits and reopens an app to apply Full Disk Access and
Screen Recording. The app that came back waited 5 seconds for permissions to settle (FR-621),
opened its window behind System Settings, and had forgotten that it was opening the switches' pages
in turn: the maintainer had to find Finish Setting Up… in the menu and click Open System Settings
again, twice.

Requirements: FR-623b, FR-076a, FR-076b ([requirements/core.md](../requirements/core.md)).

## Decision drivers

- One click for all the switches (FR-623) has to survive the restarts macOS itself asks for.
- No page of System Settings opens by itself on an ordinary start (Constitution IV).
- A development build is never mistaken for the installed app, and never runs unasked.

## Considered options

### Remember the walk for 10 minutes after its last page (chosen)

- Good: the start that follows "Quit & Reopen" goes on at once; a start at the next login is
  outside the 10 minutes and opens nothing by itself.
- Bad: a time limit is a guess at how long a switch takes to find; past it, the Owner clicks Open
  System Settings once more, as before.

### Remember the walk until every switch is on

- Bad: a Mac restarted days later would open System Settings by itself at login.

### Ask macOS not to restart the app

- Bad: there is no such request; Full Disk Access and Screen Recording take effect only in a new
  process.

### Start at Login for the installed app only (chosen)

- Good: a build in Xcode's folder can't start itself beside the installed app.
- Bad: testing the login item needs a Release build.

### Keep it for development builds, and name them apart

- Bad: an unpaired copy still opens its setup window at every login.

## Decision

- `SetupWalk` stores when a switch's page was last opened for the Owner. A start within 10 minutes
  of it, on a paired Mac, shows the setup window at once and goes on to the next switch that is
  off (`SetupStart.goOn`). Finish Later and the last switch turned on clear it.
- The setup window opens with `showInFront`, like the windows chosen in the menu, so it isn't left
  behind System Settings.
- `LoginItem` decides the login item at start: the installed app registers once, at its first
  launch; a development build never does, removes one an earlier build left, and its Start at
  Login switch is disabled.
- `AppIdentity.name` is the build's name in the setup window's title and the Quit item.

## Confirmation

`SetupWalkTests` (macOS). The restart itself (macOS's "Quit & Reopen" on a real permission) is not
run by a test: it needs a permission turned on by hand in System Settings.

## Retirement proof

Retire the walk's memory when macOS applies these permissions without a restart.

## Reversal plan

Remove `SetupStart.goOn` from `decideSetupAtStart`: a start is then as before.
