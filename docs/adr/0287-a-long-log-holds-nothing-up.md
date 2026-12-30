# 0287. A server's long log holds up neither an answer nor a start

- Status: accepted
- Date: 2026-12-30
- Amends: [0122](0122-activity-on-linux.md), [0126](0126-latchkeys-log-for-claude-on-linux.md)

## Decision

1. `latchkey_log` on a server answers from memory when the memory holds as many lines as asked for. Otherwise it reads the log for at most 5 of
   its 10 seconds. When that isn't enough, it gives the lines of the days it read through and this run's lines from memory, and says that
   earlier ones may be missing (FR-1055).
2. Reading a file happens on its own, so one read that the disk doesn't answer can't hold up the answer either. Nor does memory wait for
   an entry that is being written.
3. At its start a server connects at once. The calls that were running when the program last stopped are recorded meanwhile, from the days
   since the first of them, and the comparison with the relay's audit waits for that (FR-1050a).

## Why

The log keeps every call whole and has no size limit. On a busy server it grew to gigabytes in days, and reading it took over a minute.
`latchkey_log` looks for lines that can be rare, so it read all of it and gave no answer, although the line it needed was in memory. The
start read all of it before it connected, and a new version that isn't welcomed within 3 minutes goes back to the previous one
([ADR 0123](0123-install-updates-uninstall.md)), so a long log could undo an update.

## Alternatives

- The events in files of their own: quick to read, but it changes the stored format, and the days that are there stay slow.
- An index of the events: a second place that knows the same, which can disagree with the log.
- A longer deadline: the log grows without a limit, so any deadline is reached one day.
- Reading each file from its end: a rare line still takes the whole log.
- Shorter results in the log, or a limit to its size: it was decided to keep everything (FR-1057).

## Consequences

- After a restart on a server with a long log, older lines can be out of the tool's reach. `latchkey activity` on the server still has them all.
- The comparison with the relay's audit still reads the whole log after each connection, in the background.

## Confirmation

`TestALogTooLongToReadInTimeStillGetsAnAnswer`, `TestMemoryAnswersWhileTheDiskIsBusy`, `TestAServerConnectsBeforeItsLogIsRead`;
`fixtures/issues/log-too-long-to-read-in-time/README.md`.
