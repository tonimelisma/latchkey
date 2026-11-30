# 0219. Ask Now asks again about apps that are closed

- Status: accepted
- Date: 2026-11-29

## Context and problem

Issue #28: the sandbox check `setup-names-what-is-off` (Mail's control turned off in macOS's
permission database, then setup's Ask Now) passed on the image of 2026-11-26 and failed on the
image that starts each app once. macOS's database held the change; Latchkey never asked it.
macOS's Automation check (`AEDeterminePermissionToAutomateTarget`) answers only while the target
app runs, and Latchkey keeps the last answer (`appControlAllowed`). The warm-up ran Mail while
Latchkey ran, so "allowed" was remembered; the check quits Mail first, and Ask Now kept the stale
"allowed" and named nothing. On the earlier image Mail had never run, so it was "never asked",
and Ask Now opened it and asked. A person who turns an app off in System Settings while it is
closed sees the same: Ask Now says all is well.

Requirements: FR-623, FR-623a ([requirements/core.md](../requirements/core.md)); Constitution IV.

## Considered options

### Ask Now opens each closed app it has an answer for, hidden, and asks again (chosen)

- Good: Ask Now is the Owner's own request to check the permissions, at the Mac; it already opens
  apps hidden to ask about them (`allowControl`), and a call does the same (FR-625).
- Bad: Ask Now may start Mail, Notes, Messages, Safari or Contacts hidden, which stay running.

### Check every app at each launch, opening it

- Bad: starts apps on an unattended Mac nobody asked for (Constitution IV).

### Forget a remembered answer when the app quits

- Bad: every closed app would read "never asked", and setup would open at each start.

## Decision

`AppModel.checkAppControl` returns the apps macOS couldn't answer for; `allowAll` (Ask Now and
the first pairing) opens each of those whose remembered state isn't "never asked" hidden with
`Permissions.automationOpening` and keeps macOS's new answer (`AppModel.askAgainOpening` chooses
them), logging each ("Allow All: asked again about …").

## Consequences

- An app turned off while closed is named by Ask Now with where to turn it on.
- The sandbox check passes on the image that starts each app once.

## Confirmation

`RegressionSeamsTests.askNowAsksAgainForAClosedAppItRememberedAsAllowed`; the sandbox check
`setup-names-what-is-off`.

## Retirement proof

macOS answers the Automation check for an app that isn't running.

## Reversal plan

Remove the loop in `allowAll` and `askAgainOpening`; `checkAppControl` returns nothing.
