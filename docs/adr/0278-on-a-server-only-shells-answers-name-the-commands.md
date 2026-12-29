# 0278. On a server only Shell's answers name the commands

- Status: accepted
- Date: 2026-12-28

## Decision

The line that names the running and kept commands (FR-1032) stands under the answers of `shell_run` and `shell_check` only.
The answers of the browser, sign-in, file and log tools no longer have it.

## Why

A server runs the commands of many chats, and each can keep leftovers for hours. In one long browsing chat the line was about a
fifth of everything the AI read, though that chat had no use for it. Long repeated text pushes useful text out of the AI's memory.

## Alternatives

- Only the commands of the same chat, under every answer: the server would have to know which chat started a command, which not
  every AI service says, and the line would still repeat under answers that have nothing to do with it.
- Only what still runs, under every answer: shorter, but with the same repetition while a long command runs.
- No line at all, only `shell_check` without a job: an AI that uses Shell would forget what it left running.

## Consequences

An AI that starts a long command and then only browses is reminded of it at its next Shell call, not before. `shell_check`
without a job lists everything, as before. The Mac keeps its line under every answer (FR-322).
