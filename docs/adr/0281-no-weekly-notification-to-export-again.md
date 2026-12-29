# 0281. No weekly notification to export the passwords again

- Status: accepted
- Date: 2026-12-29
- Supersedes: [0148](0148-the-weekly-reminder.md)

## Decision

Latchkey posts no notification that asks the Owner to export their passwords again. FR-1304 is withdrawn, with its
setting (Remind me weekly to export again) and the click that started an export.

## Why

The maintainer asked for it to go. It was posted when it was due, and never noticed. Apple's Human Interface Guidelines
advise against a notification that tells people to perform a task in an app
([Notifications](https://developer.apple.com/design/human-interface-guidelines/notifications)).

## Alternatives

- Keep it, off by default: a setting for something the guidelines advise against.
- Post it more urgently, so that a Focus lets it through: it isn't urgent.

## Consequences

An export starts from setup, the menu or Settings. Settings shows when the passwords were last taken in. Notifications
about how an import or an export ended stay.
