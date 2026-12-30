# 0288. An update of the relay or a machine cuts no call off

- Status: accepted
- Date: 2026-12-30
- Amends: [0240](0240-a-call-right-after-the-relay-starts-waits-for-its-machine.md), [0282](0282-a-burst-of-commands-is-told-once-and-holds-an-update-back.md)

## Decision

1. Before the relay restarts, it sends `wrap_up` to the machines that have calls running. A call that only waits for a command or a
   page script answers at once that it still runs, and the work goes on (FR-014c). The relay's 8 seconds stay as they are.
2. A machine that restarts for its own update says goodbye with the reason `updating`. It finishes the calls it confirmed and takes
   no more. The relay holds the others for up to 40 seconds and gives them to the machine's next connection (FR-014d). The Mac app
   quits only once the answers have gone out; when a call that had just come keeps the update back, it answers that one before it
   connects again.
3. An update of the Mac app that the Owner chose to install waits until no call, command or page script of the AI's runs. It asks for no
   quiet minutes, since the Owner wants it now, and the menu says that it waits (FR-072g).

## Why

Every release restarts something. A call could wait up to 3 minutes for a command, and the relay's restart gave it 8 seconds, so the
AI got an error for a command that went on. A machine's restart answered every call in those seconds with "offline". And an update
chosen in the Mac app stopped running commands, although one that Latchkey installs by itself waits for them.

## Alternatives

- Two relays side by side during an update: both would need the one SQLite file and every machine's connection, for a gap of seconds.
- A longer wait before the relay stops: up to 3 minutes for each release, during which new requests get no answer.
- The relay answers the waiting calls by itself: it doesn't know the output so far, nor which calls only wait.
- Sending an unconfirmed call again without the machine's word: a call that ran could run twice. After its goodbye the machine
  confirms nothing more, and frames come in order, so what isn't confirmed by then never ran.

## Consequences

- A tool that does something else than wait, such as loading a page, still gets the relay's 8 seconds.
- The relay is deployed before the machines, as with every message it has to know.

## Confirmation

`TestShutdownAsksForTheAnswersOfCallsThatWait`, `TestACallThatMetTheGoodbyeGoesToTheNewVersion`, `TestAnUpdateLetsTheRunningCallFinish`,
`TestAScriptsWaitEndsWhenTheRelayWrapsUp`; on the Mac `theGoodbyeForAnUpdateOvertakesNoConfirmation` and
`anInstallTheOwnerChoseWaitsForRunningWork`.
