# 0238. Claude says who is calling in every call

- Status: accepted
- Date: 2026-12-10

## Context and problem

The Owner saw a site in use in Latchkey's browser and asked which chat, on which computer, or
whether it was Claude Duet. Nothing Latchkey kept could say. The activity log holds the Claude
app's name (FR-637), which is the same for every chat, and isn't reliable even for the app: one
report shows typed claude.ai chats calling themselves `claude-code`
(https://github.com/anthropics/claude-ai-mcp/issues/1356).

What the requests offer (read 2026-12-10): the protocol names no chat and no device
([research 2026-11-29](../research/2026-11-29-chats-scripts-and-tabs.md) §1). Connectors are
authenticated once per account and called from Anthropic's cloud, so the sign-in and the network
address are the same for every app and computer. No source says how Claude Duet's calls differ from
a chat's. Requirements: FR-637a to FR-637d ([requirements/core.md](../requirements/core.md)).

## Decision drivers

- It works with Claude's own connector, approved once, with no setup on each computer.
- The Owner's activity log answers it, without reading the relay's files.
- Store the minimum (Constitution VI): tool arguments stay out of the relay's database.

## Considered options

### Claude says it, in an argument of every tool (chosen)

- Good: the only thing found that can tell Claude Duet from a chat, and the task in plain words.
- Bad: about 60 words in each tool's definition and a few in each call; self-reported.
- Failure modes: Claude leaves it out or gets it wrong; the log then shows the app's name as
  before, or a wrong label beside the chat's mark.

### One approval per computer

Adding Latchkey to Claude Code itself on each computer, with a sign-in of its own.

- Good: proves the computer; each can be removed alone.
- Bad: only Claude Code; set up and approved on each computer; hides the shared connector there
  and changes the tools' names. The maintainer turned it down (2026-12-10).

### A hook in Claude Code that adds the label

- Bad: only Claude Code, and auto mode can refuse a call a hook changed
  (https://code.claude.com/docs/en/hooks).

### The call's id in every answer, for searching transcripts

- Bad: text in every answer; Claude Code's own id of the call does the same, unseen.

## Decision

- Every tool Claude sees has a required string `caller`. The relay removes it, as it does
  `machine`, and doesn't insist on it: chats with an older tool list keep working. It isn't
  called `from`, which the mail, calendar, reminders, maps and files tools use.
- The relay sends the machine an `origin` with the call: the caller; `chat`, 8 hex digits of a
  hash of the chat the relay already finds (ADR
  [0206](0206-a-reports-chat-is-the-one-claudes-app-names-or-the-pages-claude-names.md));
  Claude Code's id of the call (`_meta["claudecode/toolUseId"]`); the app's version and
  User-Agent; and the names of its `_meta` keys, to learn what tells the apps apart.
- The machine keeps it with the call's entry; the Activity window shows and searches it. The
  relay keeps it in the trace files only, never in the database. Problem reports leave it out.

## Consequences

- The Owner sees who made each call, and all of a chat's calls by searching for its mark.
- A label is a help in finding a chat, never proof; nothing may decide anything by it.
- For claude.ai and Claude Duet the computer stays unknown unless Claude says it.

## Confirmation

`relay/internal/mcpserver/origin_test.go`, `linux/internal/activity/origin_test.go`, and
`AuditTrailTests` on the Mac.

## Retirement proof

Claude's apps send a documented identity of the app, the chat and the device.

## Reversal plan

Drop `addCaller` from the tools and `Origin` from the call. Entries already written keep theirs;
readers ignore fields they don't know.
