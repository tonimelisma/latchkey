# Three questions from the problem reports of 2026-11-29

Four problem reports arrived on 2026-11-29. Reading them raised three questions nobody had
decided. Each one is answered here with sources and measurements; the decisions are ADRs 0206,
0207 and 0208.

## 1. Which calls belong to the chat that filed a report?

**Problem.** A report holds "the calls of that chat" (FR-1440, FR-1441), found by the connector
session. Since claude.ai and Claude Code both use the MCP protocol without sessions
(2026-07-28), no report has one, so the relay falls back to the same Claude app's calls of the
last 2 hours. All four reports of 2026-11-29 mixed other chats in: a report about Safari tabs
held a Messages search, cloud-storage work and a parcel's tracking page. Those calls also used up
the 5 MB budget, and the answers that mattered were dropped.

**What the protocol offers** (read 2026-11-29):
- The 2026-07-28 revision defines no per-request field for a conversation, a session or a client
  instance.
  - Its reserved `_meta` keys are `progressToken`, `io.modelcontextprotocol/protocolVersion`,
    `…/clientCapabilities`, `…/clientInfo`, `…/logLevel`, `…/serverInfo` and
    `…/subscriptionId`, plus the OpenTelemetry keys `traceparent`, `tracestate` and `baggage`
    (SEP-414). None of them names a chat.
  - It says a server must not take a connection or a process for a conversation.
  - Sources: https://modelcontextprotocol.io/specification/2026-07-28/basic/index and
    .../basic/transports/streamable-http.
- In place of sessions, SEP-2567 ("sessionless MCP",
  https://modelcontextprotocol.io/seps/2567-sessionless-mcp) puts state in explicit handles: a
  server-made identifier that the client passes back as an ordinary tool argument. A proposed
  `conversation-handle` `_meta` key (SEP-3318) was closed unmerged.
- Anthropic documents no conversation identifier for custom connectors or for Claude Code
  (claude.com/docs/connectors/building, code.claude.com/docs/en/mcp).
- Third parties have seen an undocumented `_meta` key, `com.anthropic/session`:
  - It appeared on a claude.ai `tools/call` (https://github.com/anthropics/claude-ai-mcp/issues/1356,
    2026-11-25). Voice mode doesn't send it, because it falls back to the 2025-11-25 protocol.
  - PostHog measured it on 92% of claude.ai's calls and 39% of Claude Code's
    (https://github.com/PostHog/sdk-specs, the 2026-11-28 change on conversation ids).
    They treat it as an opaque string.

**Measured here, 2026-11-29.**
- Claude Code 2.1.330 (`claude -p`, `User-Agent: claude-code/2.1.330 (claude-desktop, …)`) was
  pointed at a throwaway local MCP server that logged every request, and ran two separate chats.
- Every request carried the same headers (`Mcp-Protocol-Version: 2026-07-28`, `Mcp-Method`,
  `Mcp-Name`) and the same `_meta` (`clientInfo`, `clientCapabilities`, `protocolVersion`), plus
  `claudecode/toolUseId` (different on every call) and `progressToken`.
- No `com.anthropic/session` was sent, and nothing told the two chats apart.

**Options.**

| Option | For | Against |
|---|---|---|
| A. Keep "the app's calls of the last 2 hours" | Nothing to build | Other chats' calls in every report, their contents included; they push out the chat's own answers |
| B. Read `com.anthropic/session` when present | Exact for most claude.ai calls; no change Claude sees | Undocumented and could change; often missing in Claude Code and in voice mode |
| C. A handle Claude carries (SEP-2567): every answer names its call, and Claude lists those names in `feedback` | The pattern the spec recommends | Adds text to every answer of every tool; Claude must copy ids correctly, and loses them after its context is compacted |
| D. Claude names the pages it used in `feedback`, and calls in other pages are left out | Page names are already in Claude's answers; costs nothing on other calls | Narrows the window but doesn't make it exact: calls that name no page stay in |
| E. `traceparent`/`baggage` | In the spec | Not sent by either client; no chat meaning |

**Recommendation: B, with D as the fallback** (ADR 0206).
- B makes most claude.ai reports exact at once.
- D removes the clearest mistakes where B is missing.
- The trace line records how each call's chat was known (`chat:` for B), so the next reports
  show how often B is present in this relay's own traffic.
- C stays open if the fallback proves too coarse.

## 2. Should the scripts Claude ran stay blanked in reports?

**Problem.**
- FR-1448 blanks "a code or password Claude passed to a tool". The relay took every argument
  named `code` as a secret, in every tool.
- Only `logins_fill` has a verification code there. `browser_act`'s `code` (and
  `browser_script`'s) is the JavaScript Claude ran.
- So every script was "(blanked)" in all four reports, everywhere in the report.
- That script is what a report about a page needs most: in the sign-in report, the reporter's
  own workaround was a script, and the report couldn't show it.

**What else protects a report.** Every text in it goes through:
- the exact secrets (codes and passwords Claude passed, text it typed into Claude's Safari
  tabs, and values the Mac saw in password or code fields);
- the patterns (`name = value` after password, token, secret, authorization and similar names;
  bearer and basic credentials; cloud keys; private keys);
- the labels for machine names, the email address and the relay's address.

A script that types a code (`el.value = "731906"`) is the one way a script could hold a secret
that none of these catch.

**Options.**

| Option | For | Against |
|---|---|---|
| A. Blank every `code` (as before) | Simplest; fails closed | The most useful part of a page report is gone |
| B. Blank `code` only in `logins_fill`, keep it elsewhere | Scripts readable | A new tool with a secret `code` would leak until noticed |
| C. Keep `code` only in the browser's script tools; blank it in every other tool; blank what a script types (a code-shaped literal of 4–8 digits in quotes, and any literal it puts into a field's value) | Scripts readable; a new tool fails closed; a code typed by a script stays out | Two lists to keep in mind; a numeric literal of a code's shape is blanked even when it's a selector or a count |
| D. Keep the script's shape, blank every literal in it | Fewer secrets possible | Selectors and addresses are literals, so the script becomes unreadable |

**Recommendation: C** (ADR 0207). The test files a report in which a script sets a code,
carries a bearer header and has a command option after "token". The script stays readable;
the code, the bearer value and `logins_fill`'s code are gone.

The same reports showed the old `bearerLike` rule blanking a command's option
(`token --impersonate-service-account=…`) while the real token in the answer stayed. A value
that starts with `-` is no longer taken for a credential. Credentials printed in answers are the
relay session's work on `secretInText`.

## 3. Should Claude keep working in a Safari tab after it navigates by itself?

**Problem.**
- Latchkey knows a picked Safari tab by its window, its position, the window's tab count, and a
  mark its script puts into the page. A new page loses the mark.
- Until now an unmarked page counted as the same tab only while it showed an address that
  Claude's own click, typing or back was loading. The page's own note says where it is going,
  and the 2026-10-29 security reviews wrapped that note in rules.
- So the owner's tab was lost after a site's "Save & next" (a form sent, then a redirect to the
  next step) and after a script's `location.reload()`. Claude then had to list the tabs and pick
  the same tab again.
- A Safari tab of Claude's own was forgotten while the owner browsed other tabs, because its
  rule needs every other tab unchanged.

**What Safari offers.** Safari's scripting dictionary
(`sdef /Applications/Safari.app`, macOS 27) gives a tab `source`, `URL`, `index`, `text`,
`visible` and `name`, and a hidden `pid`: "The pid of the WebContent process backing the tab, if
it exists." There is no stable tab id.

**Measured in the test Mac's Safari** (a throwaway copy of the `latchkey-eval` image, macOS 26,
2026-11-29). One window had five tabs: an empty one, three on one local site, and one on another
local site. Then tab 1 went through:
1. a same-site load;
2. `location.reload()`;
3. a form POST answered with 303 to another path;
4. a load on the other site;
5. a load back on the first site.

| Step | Tab 1's pid | The other tabs' pids |
|---|---|---|
| start (Safari's own start page) | 655 | 822, 1002, 1058, 1059 |
| same-site load | 1060 | unchanged |
| reload | 1060 | unchanged |
| POST + 303 | 1060 | unchanged |
| other site | 1065 | unchanged |
| back to the first site | 1060 | unchanged |

- Every tab has its own process, even three tabs on the same site (822, 1002, 1059).
- A tab keeps its process across its loads on one site.
- A load on another site moves it to another process, and Safari brings the old one back on
  return.
- Not measured: a site's Cross-Origin-Opener-Policy, which can make WebKit change the process on
  a same-site load.

**Measured again, after the security review of a design built on `pid`** (a second throwaway
copy, same day):
- After tab 2 (pid 822) was closed, a new tab of the same site opened in its place got 822.
- After tab 1 left a site for another, a fresh tab of the first site got tab 1's old process
  (1346).
- A popup opened with `window.open` shares its opener's process (822).

So a `pid` tells that a tab kept its site, but not that it is the same tab: Safari hands a closed
or left process to the next page of that site, in any tab.

**What does belong to one tab:** its session storage (the HTML standard's per top-level browsing
context and origin storage).
- It stays through reloads and through the site's own pages in that tab (one origin).
- A new tab starts without it, even on the same site.
- Another origin has its own.
- A window a page opens gets a copy of its opener's.

**Options.**

| Option | For | Against |
|---|---|---|
| A. As before: lost, and Claude picks it again | No risk of a wrong tab | An extra call each time, easily taken for a real failure |
| B. Any page on the same site at the tab's place counts | Simple | The owner closing the tab and opening another of the same site there would be taken for it |
| C. Same place, same count, same site and same `pid` | Safari's own value | Measured wrong: a new tab gets a closed tab's `pid` |
| D. Latchkey's mark also in the tab's session storage | Per tab by definition; covers form redirects, reloads and the site's next page; a new tab has none | Only within one origin (`www.` to `online.` is another); a popup the page opens carries a copy; a key stays in that tab's session storage |

**Recommendation: D** (ADR 0208). It trusts the page exactly as the old mark did: the mark was
already in the page's own JavaScript world.
