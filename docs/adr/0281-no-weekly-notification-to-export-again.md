# 0281. The age of the passwords in the menu, not a weekly notification

- Status: accepted
- Date: 2026-12-29
- Supersedes: [0148](0148-the-weekly-reminder.md)

## Decision

Latchkey posts no notification that asks the Owner to export their passwords again. FR-1304 is withdrawn, with its
setting (Remind me weekly to export again) and the click that started an export. Instead the menu says, above Export
Passwords to Latchkey…, how many passwords Latchkey holds and when they were imported (FR-1308).

A finished import is told in a notification with a title of its own and in that line, which also shows when a Focus hides
the notification. An import that failed is told in a line of its own above it, until one works (FR-1309).
The notification says that the exported file was deleted only after Latchkey has checked that it is gone.

## Why

The maintainer asked for it to go. It was posted when it was due, and never noticed. Apple's Human Interface Guidelines
advise against a notification that tells people to perform a task in an app
([Notifications](https://developer.apple.com/design/human-interface-guidelines/notifications)), and to show status near what
it describes ([Feedback](https://developer.apple.com/design/human-interface-guidelines/feedback)).

## Alternatives

- Keep it, off by default: a setting for something the guidelines advise against.
- Post it more urgently, so that a Focus lets it through: it isn't urgent.
- A mark on the menu bar icon after a week: the mark means that setup is unfinished.
- A window with OK after an import: the guidelines advise against an alert that only informs.
- Only the menu line after an import: the Owner would have to look to know that it is done.
- Tell a failed import only in the notification and Settings: a Focus hides the one, and the menu's age of the older
  passwords looks as if all were well.

## Consequences

An export starts from setup, the menu or Settings. A copy that is getting old is
seen only by someone who opens the menu or Settings.
