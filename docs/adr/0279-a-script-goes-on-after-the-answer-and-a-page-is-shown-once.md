# 0279. A script goes on after the answer, and a page that stays the same is shown once

- Status: accepted
- Date: 2026-12-29

## Decision

For the browser on a Linux server:

1. A script that hasn't ended when `browser_act` must answer goes on in the page. The new tool `browser_check` gives its
   result, waiting up to 180 seconds for it, as `shell_check` does for a command (deadline 195 s,
   [ADR 0233](0233-a-shell-wait-of-up-to-3-minutes-and-a-200-s-cap.md)). A script that holds the page in a loop is stopped as before.
2. After an action, a page whose text and controls are exactly as the last answer showed them is only named. `browser_look` always shows it.

## Why

In a long run of 2026-12-28 the AI read a site's pages two for each call, because a script was given up on after about 20 seconds.
That took hundreds of calls, and the pause that the person wanted between two pages was kept only inside a call. The open
page's text, always the same, was a fifth of all that the AI read (`fixtures/issues/a-call-for-every-two-pages/README.md`).

A script that waits was never really stopped: Chromium has no way to end one that isn't running at the moment, so it went on while the answer said
otherwise. Letting it go on on purpose says what is true.

## Alternatives

- MCP tasks: the client would wait for the end by itself. ADR 0233 says why not yet: few clients know them, and the relay would have to
  keep results.
- A longer wait in `browser_act`: at most 200 s of the relay's cap, so a list of an hour would still take many calls, and every other
  action would get the long deadline.
- A setting that says how long a script may run: one more thing for the AI to get wrong, where the script itself says when it ends.
- A tool that opens a list of addresses with a pause between them: the script can do that and also read what it needs.
- Never showing the page after a script, or a parameter for it, as Playwright's MCP server has (`--snapshot-mode none`): a script often changes the page, and
  then the AI needs it. Playwright's own default also sends only what is new (`incremental`,
  <https://playwright.dev/mcp/snapshots>).
- Sending only the lines that changed: smaller still, but the AI would have to put a page together from several answers.

## Consequences

- What the script gathers is lost when the page goes elsewhere or the browser ends, so the tool's description says to keep it in a
  variable that can be read meanwhile. An update of Latchkey waits for a running script as for a command, and a page whose script
  runs isn't closed for a new one, both for an hour after the page was last used.
- The result stays until the next script begins in the page, so an answer that got lost can be asked for again.
- A script can't be stopped by itself while it waits. Opening an address in the page, or closing it, ends it.
- An AI whose memory was shortened may not have the page any more when it is only named; the answer says how to see it.
- The Mac's browser still gives up on such a script. Its WebKit holds back the timers of pages nobody sees, so it needs its own work.

## Confirmation

`TestALongListIsReadByOneScript` and the tests of `linux/internal/browser/jobs_test.go`.

## Retirement proof

Retire the first part when Claude's apps and the other clients document MCP tasks.
