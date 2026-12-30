# A server's log grew too long to read in time

## What happened

On a busy server the activity log had grown to gigabytes, since it keeps every call's arguments and result whole. The AI asked for
Latchkey's log to find out why an update hadn't been installed, and got no answer: `latchkey_log` read through the whole log for a kind of
line that is rare, and the relay gave up after 10 seconds. The line it needed had been in Latchkey's memory all the time.

The same slow reading stood in the way of a start. When calls had been running as the program stopped, the next start read the whole log
before it connected. A new version that isn't connected within 3 minutes goes back to the previous one, so a long log could undo an update.

## Ground truth

- The log is only ever appended to and has no size limit. A disk that is busy with the owner's commands reads slowly, or for a while not at all.
- `latchkey_log` has 10 seconds before the relay answers in its place.
- The program keeps its newest 1,000 lines since its start in memory.

## What we decided, and why

[ADR 0287](../../../docs/adr/0287-a-long-log-holds-nothing-up.md), with what we chose against.

## Must stay true

- However long the log is and however slow the disk, `latchkey_log` answers in time, with at least the lines since Latchkey started, and says
  when earlier ones may be missing.
- A server connects without waiting for its log to be read.
- Calls that were running when the program stopped are still recorded once, before the comparison with the relay's audit.

## May change

The time given to reading, the wording, and how the log is stored or searched.

## Tests

The tests put a pipe that nobody writes to in the place of a day's file: reading it waits, like a disk that doesn't answer.

- `linux/internal/latchkeylog/latchkeylog_test.go`, `TestALogTooLongToReadInTimeStillGetsAnAnswer`, with the lines in `log.jsonl`
- `linux/internal/agent/marks_test.go`, `TestAServerConnectsBeforeItsLogIsRead`
- `linux/internal/activity/activity_test.go`, `TestMemoryAnswersWhileTheDiskIsBusy`
