# 0233. A shell wait of up to 3 minutes, and a 200 s cap

- Status: accepted
- Date: 2026-12-02

## Context and problem

Two problem reports of 2026-12-02 (Mac app 0.8.290): a `git add`/`push` of a large folder and a
batch of cloud-file downloads ran as shell jobs of 5 to 10 minutes. `shell_check` waited at most
30 s, so each job took 10 to 20 checks that mostly said "(no new output)". The second report asked
for MCP tasks, so that Claude's client waits for a job instead of polling. Requirement: FR-302
([requirements/shell.md](../requirements/shell.md)); Constitution II;
[ADR 0215](0215-the-60-s-cap-stays-below-claudes-documented-tool-call-limit.md), which kept the
relay's 60 s cap because no tool needed longer.

Claude's documented limits (read 2026-12-02): claude.ai and Desktop wait "240 seconds per tool
call", and point a tool whose job can outlast that to MCP tasks
(https://claude.com/docs/connectors/building). Claude Code supports tasks from v2.1.304, through
the MCP tasks extension, whose shapes differ from the 2025-11-25 specification's experimental
tasks utility (`resultType`, `ttlMs`, `tasks/update`; https://code.claude.com/docs/en/mcp). No
document says claude.ai or the mobile apps support tasks.

## Decision drivers

- Fail fast, never hang (Constitution II): the relay answers before Claude's client gives up.
- One way that works in every Claude app, not only in Claude Code.
- The smallest correct design.

## Considered options

### Waits of up to 3 minutes, the cap at 200 s (chosen)

- `shell_run` and `shell_check` take a wait of up to 180 s (defaults unchanged: 30 s and 10 s);
  their deadline is 195 s; the relay's cap (`agentproto.MaxDeadline`) is 200 s, 40 s under the
  documented 240 s.
- Good: works in every client today; a 10-minute job takes 4 checks instead of 20; nothing new
  in the protocol.
- Bad: a call that waits holds one HTTP request open for up to 3 minutes, as Claude asked.

### MCP tasks

- Good: Claude's client waits for the job's end and fetches the result, with no checks.
- Bad: only Claude Code documents support, through an extension that differs from the
  specification, and claude.ai, Desktop and mobile document none. Latchkey would need the
  relay to keep a task's state and result between calls, which ADR 0001 VI (store the minimum)
  makes a design of its own. It stays a later step for when Claude's apps document it.

### Keep 30 s

- Bad: the reports' 10 to 20 empty checks per job.

## Decision

Waits of up to 3 minutes and a 200 s cap. Other tools keep their own deadlines; the cap only
lets a tool declare a longer one. This supersedes ADR 0215's decision to keep 60 s.

## Confirmation

`TestToolDeadline` (relay/agentproto), `TestShellWaitsUpToThreeMinutes` (linux/internal/shell)
and `ShellTests.aWaitOfUpToThreeMinutesIsTakenAsAsked` (macos).

## Retirement proof

Retire when Claude's apps document MCP tasks support and Latchkey answers long jobs with a task,
or when Claude documents a per-call limit at or below 200 s (then the cap and the waits go below
it).

## Reversal plan

The cap is one constant (`agentproto.MaxDeadline`), and the wait is `maxWait` and `deadlineMS`
in the Mac's and the Linux program's shell; change them and this ADR together.
