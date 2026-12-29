# The list of kept commands stood under every tool's answer

## What happened

On a server, one chat had asked to keep the leftovers of its commands. After that every answer of every tool ended with the list
of those commands, also the answers of the browser and in other chats. In a long browsing chat it was about a fifth of
everything the AI read.

## Ground truth

- An AI service keeps every answer in the chat, so a line that repeats is read again and again and takes the place of useful text.
- A server's commands are those of all chats, and leftovers can be kept for up to 24 hours.

## What we decided, and why

Only Shell's answers name the commands ([ADR 0278](../../../docs/adr/0278-on-a-server-only-shells-answers-name-the-commands.md),
with what we chose against).

## Must stay true

- The answer of a tool that isn't Shell's says nothing of the commands that run or are kept.
- An AI that uses Shell is told what runs and what is kept.

## May change

The wording and form of the line, and which of Shell's answers have it as long as one of them tells it.

## Tests

`linux/internal/agent/issues_test.go`, `TestOnlyShellAnswersNameTheCommands`, runs the calls in `calls.json`.
