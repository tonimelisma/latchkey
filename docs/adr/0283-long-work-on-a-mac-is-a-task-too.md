# 0283. Long work on a Mac is a task too

- Status: accepted
- Date: 2026-12-29
- Amends: [0280](0280-long-work-is-an-mcp-task.md)

## Decision

A Mac makes tasks of long commands and page scripts as a server does, with the same messages.

1. A task and its result are a file in the app's data folder, `Tasks`, until a day after the work's end. The file is sealed with the
   activity log's key, as the marks of running calls are. Without an activity log, tasks last as long as Latchkey runs.
2. For an app that takes tasks, a script in a page of the AI's goes on when it still waits 20 seconds after its call began. The page is
   asked something small first: one that doesn't answer is busy in the script, which is stopped at the call's limit as before.
3. A script in a Safari tab of the AI's is looked at every 2 seconds in the first minute, then every 10, not while the Mac is locked. One in a tab of the
   Owner's gets the plain answer, as before.
4. Stopping a script's task loads the address of a page in Latchkey's own browser again. In Safari only the result is given up.
5. When the Owner pauses the AI's access or turns the tool off, the task ends with that reason. A quit ends it with the text for a restart.
6. A finished command and its output are kept for a day, not 10 minutes, still the last 20. The numbers of commands go on across restarts.

## Why

The maintainer chose on 2026-12-29 that a Mac wakes the AI after long commands too. An AI that comes back after hours found its command
forgotten, or found another command under the old id, since each start began again at job1.

## Alternatives

- The files as they are, as on a server: what a command shows can be private, and everything else of the kind is sealed on a Mac.
- Scripts in the Owner's tabs too: such a tab is known by its place in its window, only during a call. Later it could be another tab.
- A page of the Owner's Safari loaded again to end a script: it could lose what is typed there.
- `browser_check`, as on a server, for apps without tasks: their scripts still get the answer they had. It can come when it is asked for.
- Random ids: they are longer, and two could be the same.

## Consequences

- While a script's task is followed, its page counts as used and isn't closed after 30 minutes.
- What the page does after its script went on is no action of the AI's: it opens no window and saves no file by it.
- While the Mac is locked, the task of a script in Safari goes on, and its result comes after the Mac is unlocked.
- An update waits for a page script's task as it does for a command (FR-072b), since quitting would end it.

## Confirmation

`WorkTasksTests`, `ScriptTaskTests`, `UpdateGateTests`.

## Retirement proof

Retire with [ADR 0280](0280-long-work-is-an-mcp-task.md).
