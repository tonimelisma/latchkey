# 0285. A script saves what it gathers to a file as it goes

- Status: accepted
- Date: 2026-12-29
- Amends: [0279](0279-a-script-goes-on-after-the-answer-and-a-page-is-shown-once.md), [0283](0283-long-work-on-a-mac-is-a-task-too.md)

## Decision

1. `browser_act`'s action `script` takes `save_as`, the name of a new file in the Downloads folder. The script then has two functions:
   `save(value)`, which adds a line of JSON to the file, and `progress(text)`, which says how far it is (FR-1770, FR-1771).
2. Latchkey fetches from the page once a second what was saved. The page can't call into Latchkey.
3. A task says how much was saved and what the script says of its progress, in the `statusMessage` that the app gets when it asks. The AI isn't started for it.
4. A script that ends while its requests are still open is answered with a note that what it doesn't await isn't followed (FR-1772). The
   tool's description says to await it.
5. On a Mac this works in Latchkey's own browser. A script with `save_as` goes on after its call for every app there, since the file has what
   it finds.

## Why

In the maintainer's chats, searches of hours were mostly page scripts that started a loop and answered at once. To Latchkey they had ended: nobody was told of
their end, no update waited for them, and a closed page or a restart lost what they held. AIs built backups of their own each time. The maintainer chose
on 2026-12-29 to build all three parts.

What the labs do is the same: Claude Code [writes a background command's output to a file and tells Claude of its end](https://code.claude.com/docs/en/tools-reference),
Anthropic keeps [the progress of long work outside the conversation](https://www.anthropic.com/engineering/effective-harnesses-for-long-running-agents), and
the MCP extension for tasks has [a message on how far a task is](https://modelcontextprotocol.io/seps/2663-tasks-extension).

## Alternatives

- Only telling the AI to keep results in the page's storage: a closed page or a cleared site loses them, and nobody else can read them.
- A function that the page can call at any time, or a message handler: a page could tell that it is there, and write without the AI's script.
- Fetching at the end only: that is what was lost.
- One file with all results as JSON: it is valid only at the end. Lines stay readable however the script ends.
- Following a loop that the script doesn't await: no browser says when such work ends.
- Safari's tabs too: Safari is asked only now and then, and not while the Mac is locked, so up to all would be missing from the file.

## Consequences

- What was saved in the last second before a page goes is lost.
- With `save_as` a script runs as the body of a function. On a server its value is what it returns.
- A file can stay unfinished; the answer and the task say how many lines it has.
- While a script runs, its page can see that Latchkey keeps something in it on a Mac, under a name made anew each time, as with scripts whose last value is a Promise.

## Confirmation

`linux/internal/browser/keep_test.go`, `macos/Tests/ScriptSavesTests.swift`, `WorkTasksTests.aTaskSaysHowFarItIsAndWhatAStopLeft`.
