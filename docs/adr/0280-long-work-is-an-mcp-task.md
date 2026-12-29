# 0280. Work that outlasts its call is an MCP task

- Status: accepted
- Date: 2026-12-29

## Decision

When a command, or a script in a page, goes on after its call must be answered, and the AI's app says that it takes tasks
(the MCP extension `io.modelcontextprotocol/tasks`), the answer is a task. The app then asks for its state by
itself and gives the AI the result when it is there. Any other app gets the plain answer, as before.

1. The machine that does the work keeps the task and its result, in a file of its own, for a day after its end.
   The relay keeps nothing: a task's id names the machine and when the task began, and each question goes to the machine as a `call` of
   `latchkey_task_get` or `latchkey_task_cancel`, names that no machine may offer.
2. A machine that can't be reached is no failed task. It is told as still working, with why nothing is known.
3. A restart of Latchkey ends the commands and scripts that run. Their tasks end with a result that says so.
4. These questions aren't calls of the AI's, so they are in neither record of its calls. The call that began the task is, and
   the server's log has the task's beginning and end.
5. `shell_run` on a server waits 30 seconds unless told otherwise, as its description says. It waited 180.
6. A script that asks something with a dialog ends its task with that question, since only the AI can answer it.

## Why

An AI that starts an hour's work had to ask again every 3 minutes at most, each time reading its whole conversation. The
maintainer asked on 2026-12-28 for background work that wakes the AI when it is done. Tasks are what the MCP specification has for that, and
Claude Code, claude.ai's new chats on paid plans and other clients take them now
(<https://code.claude.com/docs/en/mcp#mcp-tasks-for-server-authors>), which is what
[ADR 0233](0233-a-shell-wait-of-up-to-3-minutes-and-a-200-s-cap.md) and
[ADR 0279](0279-a-script-goes-on-after-the-answer-and-a-page-is-shown-once.md) waited for.

## Alternatives

- The Events extension: it is for what others cause, not for work the client itself began, and it is in beta.
- Notifications through the open connection: apps on the stateless protocol have none, and a result would be lost while an app is away.
- Keeping results in the relay: simpler for machines that are away, but the relay stores no results ([ADR 0001](0001-constitution.md) VI).
- Every call a task at once: a short command would take two requests, and the AI would get its answer later.
- A task that fails when its machine goes offline: the app would give up on a command that still runs.
- An input request of the extension for a page's dialog: the app would ask the person, though the AI is the one using the page.

## Consequences

- `shell_check` and `browser_check` stay, for apps without tasks and for looking at the output on the way.
- An app asks every 2 seconds in the first minute and every 10 later, or every 30 while the machine is away. Each question is a
  small message to the machine.
- Stopping a script's task loads its page again, because Chromium can't end a script that waits.
- A task ends at the latest with the machine's restart; an update still waits for running commands ([ADR 0274](0274-servers-check-every-5-minutes-and-wait-for-commands.md)).
- Macs came later the same day ([ADR 0283](0283-long-work-on-a-mac-is-a-task-too.md)).

## Confirmation

`relay/internal/mcpserver/tasks_test.go`, `linux/internal/tasks/tasks_test.go`, `TestALongCommandIsAnsweredWithATask`.

## Retirement proof

Retire when MCP has another way for an app to follow long work and the apps take it.
