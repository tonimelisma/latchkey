# 0215. The 60 s cap stays below Claude's documented tool-call limit

- Status: superseded by [ADR 0233](0233-a-shell-wait-of-up-to-3-minutes-and-a-200-s-cap.md) (the cap is 200 s, for shell waits of up to 3 minutes)
- Date: 2026-11-29

## Context and problem

[ADR 0004](0004-deadlines.md) caps a tool's declared deadline at 60 s and left open how long
Claude's hosted client waits for a tool call: it was undocumented, to be measured in M4. Claude's
connector documentation now states it: "Tool call timeout: 240 seconds per tool call" for
claude.ai and Desktop, and configurable with `MCP_TOOL_TIMEOUT` in Claude Code
(https://claude.com/docs/connectors/building, "Design within the size and timeout limits", read
2026-11-29; [research](../research/2026-10-19-core.md), "Claude's tool-call limit"). Requirement:
FR-011 ([requirements/core.md](../requirements/core.md)); Constitution II.

## Decision drivers

- Fail fast, never hang (Constitution II): the relay must answer before Claude's client gives up,
  so Claude hears Latchkey's own reason, never a client-side timeout.
- Don't guess: a documented number is the source; a live measurement only confirms it.

## Considered options

### Keep the 60 s cap (chosen)

- Good: 180 s below the documented 240 s, so every call is answered by the relay first, with
  room for the relay's own 30 s answer to a machine that is away. No code changes.
- Bad: none found; no tool needs longer than 60 s today.

### Raise the cap toward 240 s

- Bad: no tool needs it, and a longer wait only delays the answer to a stuck app (ADR 0210).

## Decision

The cap stays 60 s. ADR 0004's open question is settled by the documented limit. The live check
with real Claude (#1 T074, #5 M4) confirms it when the maintainer runs it; if Claude's client
ever cut a call off before 60 s, that check would show it.

## Confirmation

Reviewed by reading the documentation; the relay's 60 s clamp (`agentproto.MaxDeadline`) is tested by
`TestToolDeadline` in `relay/agentproto`.

## Retirement proof

Retire only if Claude documents a limit at or below 60 s, or a tool needs longer: then the cap is
set again below the new limit.

## Reversal plan

Change the clamp in the relay (one constant) and this ADR together.
