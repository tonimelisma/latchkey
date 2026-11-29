# 0207. A report keeps the scripts Claude ran

- Status: accepted
- Date: 2026-11-29

## Context and problem

- FR-1448 blanks "a code or password Claude passed to a tool". The relay took every argument
  named `code` as a secret, in every tool.
- Only `logins_fill`'s `code` is a verification code. `browser_act`'s (and `browser_script`'s)
  is the JavaScript Claude ran.
- So every script was "(blanked)" everywhere in every report of 2026-11-29, though it is what a
  report about a page needs most.
- The maintainer asked for the options to be researched and the recommendation built
  (2026-11-29). Research:
  [research/2026-11-29-chats-scripts-and-tabs.md](../research/2026-11-29-chats-scripts-and-tabs.md) §2.

## Decision drivers

- Passwords and codes never in a report (FR-1448).
- A report shows what Claude did, so the problem can be found without asking anyone.
- A new tool with a secret argument fails closed.

## Considered options

The research's options A to D. Chosen: C. Every tool's `code` stays a secret except in
`browser_act` and `browser_script`. There, the script is kept and goes through the same exact and
pattern blanking as all of the report's text. What it types is blanked: a code-shaped literal (4
to 8 digits in quotes), and, whatever its shape, a literal it assigns to a field's `.value`, sets
as its `value` attribute, or inserts with `insertText` (an automated security review of the
change, 2026-11-29).
- A, as before, hides the script.
- B would let a new tool's secret `code` through.
- D makes a script unreadable (its selectors and addresses are literals).

## Decision

`secretsIn` knows each argument's tool (`scriptTools`, `codeLiteral` in
`relay/internal/mcpserver/fullreport.go`). In the same change, `bearerLike` no longer takes a
value starting with `-` for a credential: the reports showed it blanking a command's option after
"token" (`--impersonate-service-account=…`).

## Consequences

- Reports show the scripts, with any code they type blanked.
- A script that holds a secret another way (in a variable passed to the page's own function)
  would show. That is accepted:
  - FR-1448's text typed into Claude's Safari tabs, and the Mac's field checks in its own
    browser, still blank what Claude types with `type`;
  - Claude is told never to put passwords into reports or scripts;
  - the pattern blanking catches `password = "…"`.

## Confirmation

`relay/internal/mcpserver/chatid_test.go` › `TestReportKeepsTheScriptButNotItsCodes` (FR-1448):
the script stays; a code literal in it, a password put into a field's value, text it inserts, a
bearer value in it, and logins_fill's code are gone;
a command's option after "token" stays.

## Retirement proof

The browser's tools stop taking JavaScript, or reports stop carrying arguments.

## Reversal plan

Empty `scriptTools`: every `code` is blanked again, as before.
