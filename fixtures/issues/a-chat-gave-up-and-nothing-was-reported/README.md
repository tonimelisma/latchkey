# A chat gave up, and nothing was reported

## What happened

An AI failed at a sign-in and told the person so. The person shared problem reports, but no report came of it, because
filing one was the AI's choice. In a later chat it filed one for each of several errors. Each had a part of the story, and
none said what the person had asked.

## Ground truth

- An AI may never use a reporting tool, or use it many times in one chat.
- A chat goes on after an error, often for some minutes. Nobody tells the relay when it is over: many AI apps have no
  session, and others keep one open for days.
- The relay sees the calls and never what the person asked. Only the AI's app knows that.
- `chat.json` is such a chat: a call that fails, a click that changes nothing, and a look that works 6 minutes later. Its
  tools are the test's stand-ins.

## What we decided, and why

The relay files the report by itself, one for a chat, while the person shares reports. It waits until the chat has been
quiet for 10 minutes, so that the report holds the outcome, and at most 2 hours, so that a chat that never rests is
reported too. The next report of that chat comes 2 hours later at the earliest. The AI's own report stays possible, and an
app may add its side of the chat. ADR 0276 has what we chose against: a report for each error, one at the end of a
session, keeping what waits only in memory, and asking the app for its chat.

## Must stay true

- A chat in which a call failed, or a click changed nothing, is reported without the AI, and not once for each error.
- The report holds the calls that worked too, and two reports of one chat can be seen to be of the same chat.
- Nothing is reported while the person doesn't share.

## May change

The minutes and hours, what else counts as gone wrong, the summary's wording, and what more a report holds.

## Tests

`relay/internal/mcpserver/autoreport_test.go`: `TestAChatInWhichSomethingWentWrongIsReportedOnceByItself` reads `chat.json`.
The tests beside it cover the chat that never rests, no sharing, and the app's side.
