# The error at the start of a long output was lost

## What happened

A command said at its start what went wrong and then printed much more. The AI got only the end: the last 50,000 characters on a Mac, the
last 20,000 on a server. It could neither see the error nor ask for it, and had to run the command again. Found on 2026-12-30 by comparing
Latchkey's tools with those of the AI makers' own agents, not in a report.

## Ground truth

- Programs say what matters at both ends: the first error, which often causes the others, at the start, and the outcome at the end.
- `command.sh` prints about 270,000 characters, with an error in its first line and the outcome in its last.

## What we decided, and why

An answer holds the start and the end, half each, and says in between how much is left out and how to read it (ADR 0286). Codex keeps the
start and the end the same way. Claude Code and most others save all of it as a file that the AI can read on. `shell_check` with `offset` does
that from the output Latchkey keeps in memory anyway.

Not chosen: saving the output in a file on the machine. It would put on disk what is kept only in memory, and something would have to delete it.

## Must stay true

- The answer has the output's first and last line, and says that something between them is left out.
- What is left out can be read without running the command again, as long as Latchkey keeps it.

## May change

How much an answer holds, how it is split between start and end, how much is kept, and the wording.

## Tests

`linux/internal/shell/output_test.go`: `TestTheStartOfALongOutputIsShown`. `macos/Tests/ShellOutputTests.swift`:
`theStartOfALongOutputIsShown`.
