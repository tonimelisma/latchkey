# Check for Updates did nothing

## What happened

On a Mac that an AI used all evening, Latchkey had downloaded a new version by itself. The person chose Check for
Updates, several times. No window opened and nothing said why. A newer version still, published meanwhile, wasn't found.

## Ground truth

- Latchkey installs a version it downloaded by itself only after 10 minutes in which no AI used the Mac. Seen in its
  log: the version had waited for three and a half hours. An AI called every few seconds when we looked; that there was no quiet
  10 minutes before is inferred, since the version would have been installed.
- The updater (Sparkle 2.10.0) counts such a version as a check still under way until it is installed. It ignores
  another check then, writes that only to macOS's log, and looks for no newer version. Read from its code.
- It also ignores a check while it looks for a version or downloads one by itself, for seconds. `moments.txt` has them all.
- It says at any time whether it takes a check (`canCheckForUpdates`), and says when that changes.

## What we decided, and why

The menu and Settings offer Check for Updates only when the updater takes it. While a version waits, they offer to
install that one instead, which then waits only for running work, like any install the person chose. We chose this over a
window that asks once more, since the choice already names the version and what happens, and over starting the updater
anew, which would throw away its own wait for idle time.

## Must stay true

- Check for Updates is never offered at a moment when it would do nothing.
- A version that is downloaded and waits can be installed by the person at once, without the 10 quiet minutes.

## May change

Wording, where it is offered, and how long Latchkey waits for idle time.

## Tests

- Mac: `macos/Tests/UpdateGateTests.swift`, `checkForUpdatesIsOfferedOnlyWhenItDoesSomething`
