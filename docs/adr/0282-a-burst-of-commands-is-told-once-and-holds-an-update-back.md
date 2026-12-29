# 0282. A burst of commands is told once, and a command holds an update back

- Status: accepted
- Date: 2026-12-29

## Decision

The first command after five minutes without one shows a notification. The ones after it show in the menu's activity
only (FR-307), as computer control does already (FR-507). Both use `IdleClock`.

A downloaded update of the Mac app installs only when no command runs and none ended within 10 minutes, besides the
same rule for calls (FR-072b).

## Why

An AI that works in the shell runs many commands in a row. With a notification each, a rare one, such as a finished
import of passwords, is lost among them. Apple's Human Interface Guidelines advise against several notifications for the
same thing ([Notifications](https://developer.apple.com/design/human-interface-guidelines/notifications)).

A command goes on after the call that started it was answered. Quitting for the update stops it (FR-309), and calls
alone don't show that it runs. The 10 minutes after its end are those in which its result can still be asked for.

## Alternatives

- A notification per command: the maintainer chose against it.
- Install as soon as the command ends: a result that nobody has read yet would be lost.
- A limit after which the update installs anyway: it would stop a long command after all.

## Consequences

A command that never ends holds the update back until it is stopped or the Owner quits Latchkey. What a finished command
leaves running on request (`keep_minutes`) doesn't hold it back.
