# The window that offers an update opened behind the others

## What happened

On a Mac, a person chose Check for Updates. The progress window came to the front. When the check found a new version,
the window that offers it opened behind the other apps' windows, every time.

## Ground truth

- The updater (Sparkle 2.10.0) closes its progress window first and opens the next window after that; `windows.txt` has
  the order. Between the offer and the download it returns to the main queue, so there is a moment with no window.
- It brings the app to the front only when the app isn't the active one at that moment.
- Latchkey lives in the menu bar and is in the Dock only while it has a window. It left the Dock when the progress
  window closed, which also takes an app out of the front.
- Read from the code of both. What macOS did at that moment was not recorded.

## What we decided, and why

From the person's click until the updater is done, Latchkey stays in the Dock, as if a window were open. We chose this
over a short delay before leaving the Dock, which would only guess how long the next window takes, and over ordering each
of the updater's windows to the front ourselves, which would also raise one from a check nobody asked for.

## Must stay true

- During a check the person started, Latchkey doesn't leave the Dock between two windows.
- When the check has ended and no window is open, it is in the menu bar only.

## May change

Which windows the updater shows, their order and wording.

## Tests

- Mac: `macos/Tests/WindowFrontTests.swift`, `latchkeyStaysInTheDockBetweenTheWindowsOfACheckForUpdates`
