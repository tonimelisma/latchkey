# 0276. The relay files problem reports by itself

- Status: accepted
- Date: 2026-12-28

## Decision

While the Owner shares problem reports, the relay files one for each chat in which something went wrong, without the AI
(the maintainer, 2026-12-28: "couldn't the feedback tool be deterministic"). Something went wrong when a call was answered with an error or
not in time, or when the machine says that a click changed nothing.

- It waits until the chat has made no call for 10 minutes, so the report holds how the chat went on; at most 2 hours, so a chat that never
  rests is reported too. The next report of the same chat comes 2 hours later at the earliest.
- What waits is a row in the relay's database: the chat, times, tools' names and call ids. The report itself is built from the trace when it is filed.
- The `feedback` tool stays, as optional. No answer asks the AI to use it.
- A client that can may add its side of the chat, which the relay never sees otherwise.

## Why

Whether a report came was the AI's choice: on 2026-12-28 an agent gave up on a sign-in, and what the developer got was one report for each of
several errors, each with a part of the story, and none of what the person had asked.

## Alternatives

- A report for each error: many of the same chat, each before the outcome is known.
- At the end of the connector's session: many apps have none, and others keep one open for days.
- Only in memory: a relay restarts at every release, and would lose what waits.
- The relay asking the AI's app for the chat: MCP has no such request that apps support.

## Consequences

An Owner who shares gets more reports sent, also of ordinary errors such as a wrong reference. The setting's explanation and the privacy policy say
that Latchkey sends them by itself.
