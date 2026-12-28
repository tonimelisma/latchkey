# A program that needs a sandbox of its own was called a refused write

## What happened

On a Mac, the AI ran `qlmanage`, macOS's own preview maker, to draw a page as a picture. It printed the line in
`output.txt` and made no file. Latchkey's answer said that a write had been refused and where a command may write, though
the command wrote to such a place.

## Ground truth

- `qlmanage` always starts a sandbox of its own. macOS doesn't allow that inside another, such as the fence that Latchkey
  runs commands in. It has no option to run without one.
- Outside the fence the same command works. Inside, it fails wherever it writes.
- Other programs word the same refusal differently (`sandbox_apply`, `sandbox_init`), and those were told apart already.

## What we decided, and why

The answer says that the program tried to start a sandbox of its own, since advice on where to write leads nowhere. The
fence stays as it is. For a picture of a page there is now a way without such a program (`picture-of-a-page-not-kept`).

## Must stay true

- This output is told as a sandbox inside a sandbox, and not as a refused write.
- A write that really was refused is still told as one.

## May change

The wording, and what the answer advises instead.

## Tests

`macos/Tests/IssueTests.swift`, `aProgramsOwnSandboxIsNotARefusedWrite`. A server's commands run without such a fence.
