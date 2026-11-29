# 0183. Decision log: browser control

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-10-22 to 2026-11-25 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
browser control, whose current behavior is in [the browser requirements](../requirements/browser.md). Each row keeps its alias `DL-NNN`, its
position in the log, and the date it was decided; code and docs that cited "decisions.md,
<date>" find the row here by its date.

## Decision drivers

- Every decision in one place, an ADR, with nothing lost from the log.
- The behavior each decision produced is stated in the requirements; these rows say when and why.

## Considered options

### One ADR per area, the rows unchanged

- Good: nothing reworded or lost; a reader finds an area's history in one file.
- Bad: an entry is a row, not a full MADR record.
- Failure modes: none for running code; a row whose "Where" names a file that later moved still
  names its old place.

### One ADR per row

- Good: one decision per file.
- Bad: about 425 files of one sentence each, most restating a requirement.
- Failure modes: the index becomes unreadable.

## Decision

One ADR per area, the rows unchanged, in the log's order:

| Alias | Date | Decision | Where |
|---|---|---|---|
| DL-078 | 2026-10-22 | Browser control drives the Owner's real Safari (own window, Owner's logins) through Apple Events; Owner turns on "Allow JavaScript from Apple Events" once | spec 005 |
| DL-103 | 2026-10-24 | Browser opens only http and https addresses (and about:blank) | spec 005 FR-409 |
| DL-117 | 2026-10-25 | Reading a page never returns what password, one-time-code or card fields hold; they show "(hidden)" | spec 005 FR-410 |
| DL-176 | 2026-10-29 | Claude's Safari window still closes 30 minutes after last use when Latchkey restarted or was updated in between (only while the same Safari runs) | spec 005 FR-411 |
| DL-177 | 2026-10-29 | Also when Safari restarted and brought Claude's own window back: found by its tabs (exactly one window with exactly those tabs) and only closed, never reused; Claude's tab in the Owner's window is then left alone and noted (FR-418) | spec 005 FR-411 |
| DL-220 | 2026-10-29 | Browser opens Claude's pages in a background tab of the Owner's front Safari window by default; Settings chooses a tab or a window of its own; a screenshot brings Claude's tab forward and back | spec 005 FR-412 to FR-418 |
| DL-236 | 2026-11-01 | A Safari click to another site keeps Claude's tab: the clicked link's address (read by Latchkey's own script) counts on any site; a page's own note still counts only on its own site; reverses the 2026-10-29 security review's "a click to another site loses the tab" | ("working functionality"), spec 005 research, plan |
| DL-240 | 2026-11-01 | Claude can close its own Safari tab or window (browser_act close); never the Owner's | ("open tabs and close"), spec 005 FR-419 |
| DL-248 | 2026-11-02 | Safari page pictures switch Claude's tab to the front only while its window can't be seen; when the Owner can see it, the picture comes from Latchkey's own browser of the same address | ("Switch only when hidden"), spec 005 FR-423 |
| DL-249 | 2026-11-02 | While the Mac is locked, the browser tools use a browser of Latchkey's own (WebKit, off-screen) signed in with a copy of Safari's cookies kept only in memory and dropped at unlock; Safari again once unlocked | spec 005 FR-420 to FR-422, plan D7 |
| DL-250 | 2026-11-02 | The browser used while locked answers a page's dialogs itself (alert dismissed, confirm Cancel, prompt nothing) and tells Claude what they said; pop-ups open in its one page; it identifies as the installed Safari; a cancelled load (back from memory) isn't an error | spec 005 plan D7 |
| DL-251 | 2026-11-03 | The browser tools reach every Safari tab and window just like Claude's own: list (title, address, window, which is in front), read, back, picture, click, type, script, close; Claude's own tab stays where it opens pages; work stays in the background; while locked Claude's own page stays in Latchkey's own browser and the Owner's tabs are tried through Safari (said plainly when Safari doesn't answer); withdraws "never touches the Owner's tabs" (FR-403, FR-416, FR-419) | ("Claude needs to be able to access my tabs and windows just like its own"), spec 005 FR-424 to FR-431, plan D8 |
| DL-267 | 2026-11-03 | A page's own dialogs never make Claude wait: in the tab Claude works in (the owner's too), alerts are dismissed, confirms get Cancel unless Claude's action says OK (`confirm`), prompts Claude's text (`prompt_text`) or none, and Claude is told what each said; a page already waiting on one is told within 2 s | ("25 seconds to stall on Claude is too much"; "Answer them, Claude can say OK"), spec 005 FR-432 |
| DL-278 | 2026-11-05 | Safari actions beyond click, type, script, close: keys (Return, Escape, Tab, arrows, shortcuts), hover, scrolling (page and inside an element), choosing from lists (also lists a page builds), attaching any file on the Mac to a page, and saving a link's file, an address, or the tab's own file (a PDF) into Downloads with the path in the answer; all as page scripts in the background tab, also in the Owner's tabs and in Latchkey's own browser while locked. Pictures the screen can't give (locked, display off, lid closed, or the Owner can see the window) are drawn by Latchkey from the tab's page as it is; withdraws FR-423's fresh load of the same address and FR-509's "same screen conditions" | ("all the safari stuff"), spec 005 FR-433 to FR-440, plan D10 |
| DL-298 | 2026-11-14 | Latchkey's own browser (used while the Mac is locked) takes Safari's cookies again before every page Claude opens, and when Claude asks (`browser_read sign_in_again`, which loads the page again); Safari's copy wins, cookies only that browser holds stay; nothing is written back to Safari | ("copying cookies from real browser would always work"; "allow agent to initiate real->latchkey browser cookie copy manually or could latchkey even do it itself"), spec 005 FR-441, FR-442, plan D7 |
| DL-299 | 2026-11-15 | While the Mac is unlocked, a site the owner is signed in to in Safari opens in a background Safari tab of Claude's (its own tab, per page name, the owner's front tab unchanged) and other sites in Latchkey's own browser with no copied cookies; while locked, Latchkey's own browser with Safari's cookies, sign-outs accepted; copies dropped at unlock; sign_in_again moves a page into Safari while unlocked. Cause: Target rotates its refresh token (Latchkey's log, 19:23:58). Amends the same day's "always in Latchkey's own browser" | ("when computer is unlocked, if it's a site that would require my sign-in, use my real browser. otherwise use your own"; "just copy the tokens when the computer is locked. signing me out is a side effect"), spec 005 FR-455 to FR-459, plan D13 |
| DL-300 | 2026-11-15 | Latchkey's log records each copy of Safari's cookies into Claude's pages (site, count, sign-in cookie names, age of Safari's cookie file) and each sign-in cookie a site changes there, by name, never a value, as `browser` events | ("do we need further instrumentation", then "just do what I ask"), spec 005 FR-453, FR-454, plan D12 |
| DL-301 | 2026-11-15 | No undocumented WebKit setting to make Latchkey's own browser's pages count as visible: public APIs only | ("public only"), spec 005 research "Sign-outs from Safari" |
| DL-302 | 2026-11-15 | Every answer from Latchkey's own browser begins by saying it is that browser, not Safari; the Mac's state line says locked or unlocked (optional `screen_locked` in the Mac's state, sent at once on a change); each lock and unlock is an event in Latchkey's log | ("do the undecided bits", the three proposed on 2026-11-14), spec 005 FR-443, spec 001 FR-671, FR-672 |
| DL-303 | 2026-11-15 | Claude's own pages always open in Latchkey's own browser, locked or not, never in Safari; Safari is used only for the Owner's tabs. A confirm or prompt there that Claude didn't answer in advance is held and shown to Claude, which answers it; Cancel after 5 minutes without an answer. The Settings choice of a tab or a window in Safari goes | ("why can't the browser show the pop-up to claude and let it answer?", "Own browser, Claude answers", "Cancel after 5 minutes"), spec 005 FR-444, FR-448, FR-449, plan D11 |
| DL-304 | 2026-11-15 | Claude's pages have names (like p4k2): a url without a page opens a new page; calls name their page, or use the only one; with several open, a call naming none is refused with the list; at most 10, each closed after 30 minutes unused. A call works in one of the Owner's tabs only when it names that tab | ("Page names"; Claude's apps send every chat's calls over one connection), spec 005 FR-445 to FR-447, FR-451, plan D11 |
| DL-305 | 2026-11-15 | An OK or prompt text Claude gives with an action also answers the page's dialogs up to 5 seconds after the action, in Claude's own pages only; in the Owner's tabs only during the action, as before | ("Up to 5 seconds"), spec 005 FR-450, plan D11 |
| DL-355 | 2026-11-23 | With 10 of Claude's pages open, the page unused longest gives way to a new one once idle 5 minutes; else the new page is refused | ("Close the oldest idle"), spec 005 FR-446a |
| DL-374 | 2026-11-24 | Claude's pages open in Latchkey's own background browser by default, locked or unlocked; only when the Owner asks to see what Claude does does Claude pass `show_in_safari`, which opens a background Safari tab of Claude's while unlocked. Signing in stays as before (a saved sign-in typed by Latchkey, or `sign_in_again` into Safari). The page tool is renamed `browser_look` (open chats restart) | ("all actions should default to the background browser actually, unless the user wants to see whatever's going on"; "A show in Safari option"; "As today: saved password or Safari"; "Rename it"), spec 005 FR-474, amends FR-455 |
| DL-375 | 2026-11-24 | A file a page offers to save in Latchkey's own browser during Claude's action (a `download` link, an attachment) is saved into Downloads as Safari does, marked as from the web, and the page stays; a page's save on its own, more than 5 s after Claude's action, saves nothing | ("Save it, like Safari"), spec 005 FR-475 to FR-477 |
| DL-398 | 2026-11-25 | In Latchkey's own browser, clicks, typing, keys and hover are real mouse and keyboard events (AppKit's own, handed only to that page's never-shown view), so pages get trusted events in a real keyboard's order; replaces the script-made ones there, logins_fill's typing and press included | ("Real mouse/keyboard events"; "look as much as humans look on browsers ... no complex tricks with JavaScript"), spec 005 FR-478 to FR-485, spec 013 FR-1377 |
| DL-399 | 2026-11-25 | The page's element list also lists what a person sees as clickable (the pointing-hand cursor or a click handler of its own), with its visible text and its state where it shows | ("List what looks clickable"), spec 005 FR-486 |
| DL-400 | 2026-11-25 | The owner's Safari tabs keep script actions (real events would reach a window the owner may use); only their typing's event order is fixed, and they get the clickable listing too | ("Only Latchkey's own browser"), spec 005 FR-487 |
| DL-401 | 2026-11-25 | No page-specific code and no reaching into a page's framework (React's value tracker etc.) to make actions work | spec 005 FR-488 |
| DL-402 | 2026-11-25 | The Mac tests fail on GitHub's runner because dozens of web pages share the test program's one main thread: Latchkey's waits for a page's events are woken by the page's own word instead of looking every 5 ms; typing stops and says so when the page hasn't taken the keys in time (never out of order); on GitHub the tests that open web pages run one at a time in their own step | ("App + tests"), spec 005 FR-485, FR-485a |

## Consequences

New decisions get their own ADR; these tables take no new rows. A row replaced later says so in
its own text or in the ADR that replaced it.

## Confirmation

`script/process-check` checks the rows' cited paths and links with every other doc; the
requirements each row names carry their own tests.

## Retirement proof

None needed: this is the record. A row is retired by a new ADR that says it replaces `DL-NNN`.

## Reversal plan

None: the record stays.
