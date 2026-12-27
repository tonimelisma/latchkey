# 0206. A report's chat is the one Claude's app names, or the pages Claude names

- Status: accepted
- Date: 2026-11-29

## Context and problem

A problem report holds the calls of the chat that filed it (FR-1440, FR-1441), found by the
connector session ([ADR 0164](0164-everything-for-that-chat.md)). claude.ai and Claude Code now
use the MCP protocol without sessions (2026-07-28), so every report fell back to the same Claude
app's calls of the last 2 hours. The four reports of 2026-11-29 all mixed in other chats, whose
calls also used up the 5 MB budget. The protocol defines no conversation id, and Anthropic
documents none. The maintainer asked for the options to be researched and the recommendation
built (2026-11-29). Research, options and measurements:
[research/2026-11-29-chats-scripts-and-tabs.md](../research/2026-11-29-chats-scripts-and-tabs.md) §1.

## Decision drivers

- A report holds the chat's calls and not another chat's (store the minimum, Constitution VI: other
  chats' contents don't belong in it).
- No change to the answers of other tools; no burden on Claude in calls that aren't reports.
- Never guess: what the client doesn't say stays unknown, and the report says how its chat was found.

## Considered options

The research's options A to E. Chosen: B, reading `_meta["com.anthropic/session"]` when a call
carries it, with D as the fallback: `feedback`'s new `pages` argument, which leaves out calls
that worked only in other pages.
- C, a handle in every answer that Claude lists back, was left for later: it adds text to every
  tool's answer and depends on Claude copying ids. It stays the next step if the fallback proves
  too coarse.
- A was the problem; E is sent by neither client.

## Decision

- `sessionOf` is the connector session when there is one. Otherwise it is the chat Claude's app
  names in the call's `_meta["com.anthropic/session"]`, a string of at most 512 bytes, kept only
  as `chat:` plus 24 hex digits of its SHA-256.
- That value fills the trace line's `session`, so everything a session gives a report applies
  to it, including earlier chats that used the same pages. The report's `chat.how` says
  "named: …".
- When a call names no chat, the app's calls of the last 2 hours are taken as before. When
  `feedback` lists `pages` (page names only, at most 32), a call whose arguments or answer name
  only other pages is left out as another chat's. `chat.how` names the pages and how many calls
  were left out.

## Consequences

- Reports filed from claude.ai's typed chats should hold one chat. Claude Code without the key
  and voice mode get the narrowed window.
- The key is undocumented. If it disappears or changes meaning, reports fall back to the window,
  and `chat.how` shows which way each report went. FR-1441a stays unverified until a real report
  shows `named` (the requester's own chat, not a test).
- No raw value Anthropic sends is stored.

## Confirmation

`relay/internal/mcpserver/chatid_test.go`:
- `TestReportTakesTheChatClaudesAppNames` (FR-1441a): two chats of one app; the report holds the
  filing chat's two calls, not the other's, and no raw id.
- `TestReportWithoutAChatLeavesOutOtherChatsPages` (FR-1441b): a call in another page is left
  out, and `how` names the pages.

## Retirement proof

Claude's apps send a documented conversation id, or sessions come back. Either is read instead,
and the chat is found exactly without the undocumented key.

## Reversal plan

Make `sessionOf` return only the connector session and drop `pages` from `feedback`: reports
fall back to FR-1441's 2-hour window. Old trace lines with `chat:` sessions then match nothing
and are left out of new reports' chats, which is harmless.
