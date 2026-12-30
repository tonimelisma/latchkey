# 0286. A long output shows both ends and can be read again, and the AI says how much it wants

- Status: accepted
- Date: 2026-12-30
- Supersedes: [0050](0050-output.md)
- Amends: [0043](0043-reading.md), [0049](0049-jobs.md), [0120](0120-shell-on-linux.md), [0121](0121-files-on-linux.md)

## Decision

1. An answer about a command holds at most 50,000 characters of its output on a Mac and 20,000 on a server, as before. Of a longer output it
   has the start and the end, half each, and between them how many characters are left out and which call reads them (FR-305).
2. `shell_check` takes `offset` and `length` with `job`, and gives that part of all the job's output, in characters from its start. It doesn't
   wait, and what is new stays new for the next check (FR-305a).
3. Latchkey keeps an output's first part and its newest one: 250,000 of 1,000,000 bytes on a Mac, 128 of 512 KB on a server. Where the rest
   was, a note says how much isn't kept.
4. `files_read` takes `length`. More than fits in one answer gives what fits, with the offset to read on from (FR-217).
5. Control sequences are removed, and of a line that was drawn again its last version stays (FR-304), as before.

## Why

The first error, which often explains the others, stands at an output's start, and only the end was shown. The maintainer asked on 2026-12-30 for
tools that work as those in the AI makers' own agents do:

- Codex [keeps the start and the end](https://github.com/openai/codex/blob/main/codex-rs/utils/string/src/truncate.rs), half each, and says how
  much it cut.
- Claude Code [saves a long output as a file](https://code.claude.com/docs/en/tools-reference), which Claude can read on, and its `Read` takes
  `offset` and `limit`.
- Kimi Code's `Read` [takes `max_chars` and `n_lines`](https://github.com/MoonshotAI/kimi-code/blob/main/docs/en/reference/tools.md) and says how
  to read on.

## Alternatives

- Only the start and the end: what is between them would take another run of the command, which can change things twice.
- The whole output in a file on the machine, as Claude Code does: it would put on disk what is only in memory, and something would have to
  delete it. Reading the kept output gives the same.
- Lines instead of characters for `length`: `offset` counts characters, and one line can be longer than an answer.
- Refusing a `length` that doesn't fit: it costs a call and tells nothing that the part and its offset don't.

## Consequences

- While a command prints more than is kept, an offset in its newest part points further on as time goes by. Once it has ended, offsets stay.
- A job is forgotten as before, on a server 10 minutes after its end, on a Mac after a day, and its output with it.

## Confirmation

`linux/internal/shell/output_test.go`, `macos/Tests/ShellOutputTests.swift`, `TestReadText`, `FilesToolTests.aLongFileSaysHowToReadOn`;
`fixtures/issues/error-at-the-start-of-long-output/README.md`.
