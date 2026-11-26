# Plan 005: Browser control — HOW

Derived from `spec.md`; evidence and low-level choices in `research.md`.

## D1. Tools

Claude sees consolidated tools (the maintainer, 2026-10-23: 15 tools in all, from 45): the table below. The operations listed after it are their internals, each reached by an `action` or by which arguments are given.

| Tool | Level | readOnly | destructive | Operations behind it |
|---|---|---|---|---|
| `browser_read` (url?, new_tab?, back?, tab?, tabs?, screenshot?, offset?) | Read only | yes | no | open, back, pick a tab, tabs, screenshot, read (FR-412 to FR-416 in a tab; any tab, FR-424 to FR-431, D8) |
| `browser_act` (action: click, type, select, key, hover, scroll, upload, download, script, close; tab?; …) | Read & write | no | yes | click, type, script, close (in the tab Claude works in, D8); select, key, hover, scroll, upload, download (D10, 2026-11-05) |

Operations:

| Tool | Level | readOnly | destructive | Serves |
|---|---|---|---|---|
| `browser_open` (url, new_tab?) | Read only | yes | no | FR-401, FR-409 |
| `browser_read` (offset?) | Read only | yes | no | FR-401, FR-404, FR-405, FR-410 |
| `browser_tabs` (select?: a tab reference like "4213.2", or a number) | Read only | yes | no | FR-401, FR-424, FR-425, FR-430 |
| `browser_back` | Read only | yes | no | FR-401 |
| `browser_click` (ref) | Read & write | no | yes | FR-402, FR-408 |
| `browser_type` (ref, text, submit?) | Read & write | no | yes | FR-402, FR-408 |
| `browser_script` (code) | Read & write | no | yes | FR-402, FR-408 |
| `browser_key` (keys, ref?) | Read & write | no | yes | FR-433, FR-440 |
| `browser_hover` (ref) | Read & write | no | yes | FR-434, FR-440 |
| `browser_scroll` (direction?, amount?, ref?) | Read & write | no | yes | FR-435, FR-440 |
| `browser_select` (ref, options) | Read & write | no | yes | FR-436, FR-440 |
| `browser_upload` (ref, paths) | Read & write | no | yes | FR-437, FR-440 |
| `browser_download` (ref?, url?) | Read & write | no | yes | FR-438, FR-440 |

All declare `openWorldHint`. Deadline 30 s. A page screenshot (`browser_screenshot`) comes with
spec 006, since it needs the screen.

## D2. Safari through Apple Events

(Since 2026-11-15, D11: Claude's own pages are Latchkey's own browser's. The window and tab of
Claude's own in Safari described in D2 and D6, their memory file, the Settings choice, and the
idle closing are removed with their code; the scripts, the survey, the mark and its check, and
the navigation rules below now serve the Owner's tabs, D8, as `SafariBrowser`.)

AppleScript through the shared `osascript` runner (spec 002): opening makes a new window the
first time (its id is remembered) and later loads pages or adds tabs in that window only
(FR-403). `do JavaScript` runs in that window's current tab. Claude's text, URLs, and scripts
travel as arguments, and values put into page scripts are JSON-encoded. A closed window is
noticed and replaced on the next open. Each use notes the time; a minute timer closes the
window (by its id, never another) once it is 30 minutes unused, and forgets it (FR-411). The
id, the last use, and which run of Safari it belongs to (process id and launch time) are kept in
`safari-window.json` in the support folder, so a restarted Latchkey picks the window up again,
but only while the same Safari runs: after Safari restarts, the id could be one of the Owner's.
So each minute the timer also notes the addresses of Claude's own window's tabs (and forgets a
window the Owner closed). After Safari restarts, that window is found again when exactly one
visible window has exactly those tabs, tried each minute and at Claude's next page in the first
5 minutes after Safari starts, while it brings its windows back (never starting Safari), then
given up; the tab list is cleared whenever Claude's window changes. Known by its addresses alone, it is
never used for Claude's pages: it is only closed once 30 minutes have passed since Claude last
used it, and only if it is still the one window with those tabs; otherwise it is left open and
noted. Claude's tab in the Owner's window has lost its mark after a restart, so it is left alone;
when some tab shows Claude's last address, a Left Behind entry says Latchkey lost track of it
(FR-418).

The address Claude asks to open is checked before anything goes to Safari (FR-409): tabs and
line breaks are removed and the ends trimmed (as browsers do), an address without a scheme gets
`https://` (a host and port like `localhost:3000` counts as no scheme), and the result must parse
as `http://` or `https://` with a host; `about:blank` is the one other address. Anything else
(javascript:, file:, data:, blob:, app schemes, text that isn't an address) is refused with a
tool error naming what is allowed. FR-409 covers only that address: where a page goes after a
click, typing, or Claude's own script is Read & write, which may run script in the page anyway.

## D3. Reading and acting

One page script returns title, URL, visible text (40,000 characters from `offset`), and up to
400 visible links, buttons, fields, and choices, each tagged with a reference stored on the
element (`data-latchkey="e12"`). The answer as a whole stays within Claude's result size (40,000
characters, FR-405; 2026-10-29: a Wikipedia article came back as 71,455): the list of links,
buttons, and fields takes at most 20,000 (a link on the page's own host shows its path only;
those that don't fit are counted, and a script can find them), the text gets the rest, and the
answer names the offset to read on from ("Characters 0–24518 of 70184. Read on with browser_read
and offset 24518."). Offsets count as JavaScript does (UTF-16). `browser_read` with a url and
an offset opens the page and reads it from the offset. Click and type find the element by
that reference; typing sets the value the way frameworks expect and fires input and change
events; submit uses the field's form. After an action, Latchkey waits for the page to finish
loading (at most 15 s) and returns the page's new title and URL. Every reading result starts by
saying the content is the website's, not instructions (FR-404).

A field's current value comes with it (first 100 characters), except for secrets (FR-410):
inputs of type `password`, and inputs and text areas whose `autocomplete` contains
`current-password`, `new-password`, `one-time-code`, `cc-number`, or `cc-csc`. Those are listed
with "(hidden)" in place of the value when filled in, and nothing when empty, so reading (a
Read only tool) never returns a password the browser filled in. Typing into them works as for
any field. Claude's own script (Read & write) can read anything in the page, as before.

## D4. Setup and errors

The setup window gains two steps while Browser isn't Off (FR-406): Automation for Safari (as
for Notes and Messages), and "Allow JavaScript from Apple Events", with instructions and a
Check button that opens a blank Safari window, runs one line of script, and closes it (the
setting can't be read reliably from Safari's preferences). A tool that hits the missing setting
explains where to turn it on.

## D5. Levels

New capability `browser`, levels Off / Read only / Read & write, starting Read & write (FR-407).
Clicks, typing, and scripts return an activity for the trace and the menu (FR-408); they don't
notify, as one task can mean dozens of clicks.

## D6. Claude's page as a tab in the Owner's window (2026-10-29)

Serves FR-403, FR-411 to FR-418. Settings → What Claude Can Do → Browser has "Claude Opens Pages
In": "A Tab in Your Safari Window" (default) or "A Window of Its Own" (D2, as before). The choice
is the user default `browserPlace` (`tab` or `window`), read each time Claude opens a page; the
other operations follow whichever Claude has. A changed choice closes Claude's previous tab or
window at the next page Claude opens (FR-417).

- **Opening** (FR-413, FR-414): `make new tab at end of tabs` of the first Safari window that has
  a current tab (front to back), without making it the current tab, so the Owner's tab stays in
  front. With no such window, a new window, found as in D2 by the id that wasn't there before.
  Later pages load in that tab (`set URL`), also with `new_tab` (FR-416).
- **Knowing Claude's tab**: Safari's tabs have no id; only a position. Latchkey keeps the window
  id, the tab's position, the window's tab count, the tab's last address, and a random token.
  Before every script it puts the token on Claude's page as a hidden property
  (`window.__latchkeyTab`, not enumerable). Before each use, one script surveys the window: for
  each tab only whether it shows Claude's last address and, for the tab at Claude's position and
  tabs at that address only, whether it carries the token ("yes"/"no"). Nothing else of the
  Owner's tabs is read, and no script of Claude's runs in them. Latchkey then picks (pure Swift,
  `TabSurvey.pick`): the tab at Claude's position if marked; else, while a page Claude loaded is
  loading (a new page has no mark yet), the tab at that position if the tab count is the same and
  the tab shows that page's address; else a marked tab at Claude's last address (tabs moved).
  Otherwise none: Latchkey forgets the tab, notes it lost track of it (FR-418), and Claude is told
  its page isn't open.
- **Claude's own navigation** (security review, 2026-10-29): "a page Claude loaded is loading" is
  its own record, not the time of Claude's last use, which every Apple Event (the survey too)
  refreshes, so it could stay open for ever. It starts when Claude opens a page (the address
  asked for) and when Claude's marked page reports that it is going to another page: the mark
  script also listens for the Navigation API's `navigate` event, and every script in Claude's
  tab ends by taking the address it noted (clicks, forms, `back`). Real Safari (2026-10-29)
  times this differently from the WebKit view: `location.href` fires the event during the
  script and the page is gone by the next `do JavaScript`, and a link, a form, or back fires it
  only after the script has returned, usually after the new page has replaced the old one. So
  the note is taken in the same run as the script (`PageScripts.inTab`); the click script also
  answers the address of the link it clicked when the link opens in the same tab, read after the
  page's click handlers, and the back script the address of the history entry it goes to
  (Navigation API `entries()`); and after a click, typing, or back the acting AppleScript asks
  for the note again every 0.05 s for up to about 0.6 s, stopping at a note, at a page without
  Latchkey's note (the new page answers `null`), or when the window's tab count changed. All
  three are the page's word and count only as notes do (same site, one per action, only in
  Claude's click, typing, or back). The note is the event's
  destination only, kept in the listener's own variable and read through a getter that can't be
  changed (page code can't write it; a note the page put there first is ignored); it comes back
  JSON-encoded on one line, the AppleScript removes line breaks from it, and Latchkey uses it
  only when it decodes to one http(s) address without spaces. One note counts per action of
  Claude's (each tool call), and the start is set at most once per action: in an action that
  opened a page, a note only adds its address. It lasts the settle limit plus 1 s (16 s) from
  that moment, and only
  for those addresses, in the spellings a redirect to https, www., or a final / gives. A page
  that goes elsewhere (other redirects, a navigation the page starts later without a script of
  Claude's seeing it) makes Latchkey lose the tab: it stays open and is named (FR-418).
- **Checking again before acting** (security review, 2026-10-29): every script that acts on
  Claude's tab (script, load, bring forward, close) starts by checking, in the same script, that
  the tab count is the same and the tab at Claude's position carries the mark (the yes/no check)
  or, during Claude's navigation, shows one of its addresses. Otherwise it does nothing and
  answers "moved"; Latchkey surveys again once. The mark is only put on a tab that passed this
  check. Bringing the Owner's tab back after a screenshot also needs Claude's tab, still
  marked, in front.
- **Screenshot** (FR-415): one script remembers the tab in front, brings Claude's tab forward, and
  answers its title; after 0.3 s for Safari to draw it, the window is captured as before; then a
  script brings the remembered tab back only if Claude's tab is still in front.
- **Idle close** (FR-411): Claude's tab is closed by the same survey and check, with no
  navigation allowance, so an unmarked tab at its position is never closed; when the check fails,
  the lost tab is noted. `safari-window.json` gains the tab (position,
  count, address, token), so a restarted Latchkey closes it too, in the same run of Safari.
- **Tabs** (FR-416): the tab list shows Claude's tab alone as tab 1; switching to another number
  is refused with a hint to open a page instead.

## D7. While the Mac is locked: a browser of Latchkey's own (FR-420 to FR-422, the maintainer 2026-11-02)

Seen live 2026-11-01: with the Mac locked, Safari answers the first script and then no more (every
script times out). Latchkey never gets around the lock (spec 001 FR-661). Tried live while locked
on 2026-11-02: an off-screen `WKWebView` in a process of its own loaded a page, ran its scripts,
went to an address and back, and drew a full picture of the page (`takeSnapshot`); a link
clicked by a script didn't navigate there, so the click follows the link's address itself.
Options the maintainer was shown: nothing while locked; the built-in browser for public pages; the same
with Safari's sign-ins. Chosen: with Safari's sign-ins. `LockedBrowser` (main actor) is one
off-screen `WKWebView` with a `.nonPersistent()` data store, so nothing reaches the disk; when it
is made it reads Safari's `Cookies.binarycookies` (Full Disk Access, which setup asks for;
`SafariCookies`: the long-known format, bounds-checked, expired ones left out; read live
2026-11-02: all 3,530 cookies of 1,393 sites) into that store. The browser tools ask
`BrowserCapability.lockedRoute` on each call: locked, the built-in browser; unlocked, it is
discarded with its cookies and Safari answers. It runs the same `PageScripts`, so answers look
the same; one page, no tabs; screenshots are its own drawing (no screen permission needed).
Since 0.8.79: a page's dialogs are answered by Latchkey (alert dismissed, confirm Cancel so a page
never gets a yes, prompt nothing) and told to Claude before the next page; a link or script that
opens a new window opens in the one page; the view identifies as the installed Safari (Google's
sign-in refuses embedded browsers; checked live locked: signed in to Google and GitHub); a load
cancelled by the next one or back from memory (-999) isn't a failure; a page that changes without
loading (pushState) counts as loaded once its address changed. Risks: Safari's cookie file format isn't documented (a change shows as no sign-ins, not as a
failure); a site that ties a session to Safari itself may ask to sign in.

Since 2026-11-14 (FR-441, FR-442; the maintainer): the copy is no longer made once. Seen 2026-11-14: Amazon
answered Claude signed out, with an empty cart, in this browser, while Safari was still signed
in and Safari's file held Amazon's sign-in cookies with 345 days left. `takeSafarisCookies`
reads Safari's file again before each page Claude opens (`open`), and when Claude asks
(`browser_read sign_in_again`, which then loads the page again): it asks the store for what it
holds (one call) and sets only Safari's cookies that are missing or differ in value, so a
second copy costs a file read and a handful of writes, not 3,000 (a store just made is filled
without asking: WebKit doesn't answer what a store holds before it is in use, seen live
2026-11-14, locked, when the first page never came; and when it gives no answer in 2 s, every
cookie is set again). Safari's value wins for a
cookie both hold; a cookie only this browser holds stays (a site's own step-by-step state).
It isn't done on click, type, or back: those are steps inside one visit, where swapping a
cookie under the page could break a form's own token; the page Claude gets there can be
loaded again with `sign_in_again`. Nothing goes back to Safari: its file can't be written
safely while Safari runs. Known limits: Safari writes its file a little after a change, so the
copy can be moments behind; a site that refuses this browser itself stays signed out however
fresh the copy.

## D8. The Owner's tabs and windows (the maintainer, 2026-11-03)

Serves FR-424 to FR-431, and FR-403, FR-416, FR-419 as amended. the maintainer, answering a bug report
(`browser_read tabs:true` said "Claude's Safari page isn't open" when asked about his tabs):
"Claude needs to be able to access my tabs and windows just like its own."

- **The list** (FR-424, FR-431): one AppleScript (`allTabs`) walks Safari's windows front to
  back, keeping those with a current tab (browser windows), and answers for each its id, the
  number of its front tab, and each tab's number, title, and address (tabs and line breaks in
  titles become spaces). No page script runs for the list. Latchkey adds which tab is Claude's
  (its tab found as in D6, or the front tab of Claude's own window) and which one Claude works
  in. Each tab is named by a reference, the window's Safari id and the tab's number:
  `4213.2`. The answer starts by saying titles and addresses are the websites' (FR-404), stays
  within Claude's result size (titles cut at 150 characters, addresses at 400; tabs past the
  limit counted), and ends by saying how to pick one.
- **Picking a tab** (FR-425): `browser_read` with `tab` (a reference, or a bare number: that
  tab of the window holding Claude's page, else of the front window), or `browser_act` with
  `tab` before its action. A tab that is Claude's own tab, or a tab of Claude's own window (where
  Claude's window switches its front tab, as before), makes Claude work in its own page. Any
  other tab becomes the tab Claude works in: one script (`tabPick`) checks the window and tab
  are there, puts Claude's mark (D6) on its page with a token of its own, and answers the
  window's tab count and the tab's address; nothing comes forward (FR-427).
- **Working in it** (FR-425, FR-427, FR-429): the tab is kept as Claude's tab is (window id,
  position, tab count, address, token), and every operation that works in Claude's tab works in
  it, through the same survey, guard, scripts, and navigation rules (D6): the same-site rule for
  a page's own note, and since 2026-11-01 the clicked link's address on any site. The one
  difference in the guard: when Safari let no script mark the tab's page when it was picked (an
  empty tab, Safari's own pages), the tab passes while it shows the address it had then; that
  address never changes afterwards, so no navigation can move it. When the tab isn't surely
  found, Latchkey stops working in it, touches nothing, notes nothing as left behind (the tab
  is the Owner's), and tells Claude to list the tabs again; the rest of that call never falls
  back to Claude's own page. A picture follows FR-423 as for Claude's tab: an Owner's tab already in front is
  pictured at once; one behind another is switched forward only while its window can't be seen.
- **Opening a page** (FR-426): always in Claude's own tab or window (D2, D6); Claude then works
  in its own page again.
- **Closing** (FR-428): `browser_act close` closes the tab Claude works in, through the guard
  without the navigation allowance; an Owner's tab closed this way is the Owner's request, so it
  is not a Left Behind entry. Then Claude works in its own page again.
- **How long** (FR-425): the tab Claude works in is kept in memory only (not in
  `safari-window.json`): a restart of Latchkey forgets it, and so does 30 minutes unused (the
  idle timer of FR-411, which only forgets it; it never closes an Owner's tab).
- **Locked** (FR-430): the Owner's tabs exist only in Safari, so while the Mac is locked the
  list, a pick, and every call while Claude works in an Owner's tab still go to Safari; only
  Claude's own page is Latchkey's own browser (D7). The list also names that browser's page.
  Safari stopped answering while locked on 2026-11-01 but answered the list three times and a
  page script three times while locked on 2026-11-03 (research.md), so Latchkey tries: a list
  Safari doesn't answer says the Owner's tabs need the Mac unlocked, and any other call that
  times out while locked says Safari answers again once someone unlocks the Mac. While locked,
  each Safari script has 12 s instead of 25 s (2026-11-15), so a call of two or three scripts
  is told within the relay's 30 s. Opening a page
  uses Latchkey's own browser (FR-420) and makes Claude work in its own page again.
- **Answers** (FR-431): every answer from an Owner's tab starts by naming it ("In the owner's
  Safari tab 4213.2, not Claude's own").

## D9. A page's own dialogs (FR-432, the maintainer 2026-11-03)

Found by trying it in real Safari (2026-11-03, a background tab Latchkey's way, with a page that
shows an alert): while a page waits on its own dialog, every `do JavaScript` in that tab, and
even its `text` and `source`, waits for Apple Events' time limit (-1712); its name and URL still
answer, and so do other tabs at once, also right after (Safari as a whole never stalled).
Setting the tab's URL replaced the page in 0.2 s and closing it worked. Accessibility shows no
sheet for a background tab's dialog (it appears when the tab comes to the front). This is the
most likely cause of the locked-Mac stalls seen on 2026-11-01 (a dialog no one could see or
answer); the time limit was 25 s (ScriptRunner).

- Answers in the page: each page script starts with `PageScripts.dialogAnswers`, which replaces
  `alert`, `confirm`, and `prompt` in the page and the frames it can reach (once per document)
  with ones that answer at once as Claude's action says (default Cancel, no text) and note what
  they said; the same AppleScript run then takes the notes (`takeDialogs`, 2 s limit) and they
  come with the answer, worded as in Latchkey's own browser (`PageScripts.dialogNote`, at most
  5, 200 characters each, no «»). Latchkey's own browser answers through WebKit's delegate the
  same way. `browser_act` takes `confirm` (true: OK) and `prompt_text`, for that action only:
  the answer is passed with the action (never kept as state another call could pick up), and
  the take, in the same AppleScript run right after it, sets the page back to Cancel and no
  text; in one of the Owner's tabs it also puts the page's own dialogs back, so his page
  behaves as before once Claude's script is done (security review 2026-11-03). A page can
  restore its own functions; then its dialog waits, and the next check below says so.
- A page that already waits (its dialog came before the answers were in, e.g. at load): every
  check of a page (the mark check in the survey and the guard, picking, putting a tab back) has
  a 2 s limit (since 2026-11-15, 10 s for the survey and picking and 6 s for the guard right
  after: a busy or paused background tab took longer and was told as a dialog, and an idle
  Safari took 12 s to answer its first script, then 0.5 s; Claude is told it may be either); on -1712 the survey marks the tab waiting, and a script refuses at once
  (`dialogWaiting`). The tab is still Claude's only when it is where it was, shows its last
  address, and the window's tabs (their number, order, and addresses, as one SHA-256
  fingerprint) are exactly as when Claude's mark was last seen there; it can then be loaded
  over (`tabLoad`) or closed, with that address standing in for the mark (security review
  2026-11-03: an address alone could be another tab's). Claude's own window gets a 2 s `do JavaScript "1"`
  first. The Owner's tab is left alone: its dialog shows when he brings the tab forward.
- Options weighed: a shorter time limit for every script (wrongly fails slow pages; still a
  wait), refusing the Owner's tabs while locked (refuses what works, and dialogs happen unlocked
  too), Accessibility checks for sheets (they don't show a background tab's dialog).

## D10. Keys, hover, scrolling, lists, files, and pictures without the screen (2026-11-05)

Serves FR-433 to FR-440 (the maintainer: "all the safari stuff"). Options, tried against real Safari,
in `research.md` ("Keys, hover, scrolling, files, and pictures"). Every action is a page script
(`PageActions.swift`), run like a click: through the survey, the guard, and the mark of D6 and
D8, so it works in Claude's background tab and in the Owner's tab Claude works in, never brings
anything forward, and runs the same in Latchkey's own browser while the Mac is locked (D7).
Values go into the page as one JSON text through `literal(...)` only. Each answers "ok", a tab,
and JSON of what it did; "missing", "nooption", "notfile", "single", "nolink" become the errors
Claude reads. Keys, a choice, and attaching count as Claude's own action that may navigate
(a key that sends a form, a list that loads a page), with the click's note rules and settle
wait; hover and scroll don't.

- **Keys** (FR-433): keydown, keypress for characters, and keyup on the focused element (the
  field `ref` names is focused first), with key, code, keyCode, and modifiers as a keyboard
  sends them. Where the page doesn't take the key itself (`preventDefault`), the script does
  what the browser would: a character or Backspace edits the field (beforeinput and input
  events, at the cursor), Command or Control-A selects all, Return sends a field's form
  (`requestSubmit`) or clicks a button or link, Space clicks a button, Tab and Shift-Tab move
  the focus through the page's focusable elements, arrows and Home/End change a list's choice,
  and keys that scroll scroll the nearest part that scrolls. Escape and shortcuts reach the
  page's own handlers. The answer lists what each key did. Names: Enter/Return, Escape/Esc, Tab,
  Backspace, Delete, Space, the arrows (also up/down/left/right), Home, End, PageUp, PageDown,
  single characters, and `cmd+`, `ctrl+`, `alt+`/`option+`, `shift+` before them; at most 50
  keys per call, given as a list or as one text split at spaces.
- **Hover** (FR-434): pointerover, pointerenter (on the element and its parents),
  mouseover, mouseenter, pointermove, mousemove at the element's middle (scrolled into view).
  The answer counts the elements that became visible.
- **Scrolling** (FR-435): a wheel event first (maps and carousels scroll themselves); unless the
  page took it, the nearest part that scrolls (from `ref`, else the page) moves by `amount`
  pixels or 90% of what shows, or to the top or bottom. The answer gives the position, the most
  it can be, and whether anything moved. Reading a page lists up to 20 parts that scroll on
  their own (`scrollable`).
- **Lists** (FR-436): a `select` gets the options whose text, label, or value match (several in
  a `multiple` one), then input and change; a list the page builds (role combobox, listbox,
  menu, or a popup button) is opened with a click and the matching item (role option, menu item)
  gets pointer and mouse events and a click. An option that isn't there is refused with up to
  50 that are (website text). Reading a page also lists combo boxes, list boxes, menus,
  switches, radios, and elements with `aria-haspopup`.
- **Attaching files** (FR-437): `BrowserDownloads.attachments` reads each path (a `~` path too;
  folders refused; at most 30 MB together), the type from the extension. The page script
  builds `File`s from the bytes (base64) into a `DataTransfer` and sets the file field's
  `files`, then input and change, as a picked file; a field that takes one file refuses more; a
  label or wrapper with one file field inside uses it; any other element gets dragenter,
  dragover, and drop with the files (refused when the page takes neither). Reading a page lists
  file fields also when hidden (labelled "(hidden file field)"). A script longer than 200 KB
  (most attachments) can't go as an `osascript` argument (macOS allows about 1 MB for all of
  them): it goes in a file only the Owner's account can read (`0600`, in a `0700` folder of the
  temporary folder), which the AppleScript itself reads (`Script.readCode`), removed right after.
- **Saving files** (FR-438): the page fetches the file (`fetch`, the page's cookies and session;
  a file the page made itself, `blob:` and `data:`, too): the link `ref` names, `url`, or the
  page's own address; the result waits in the page under a hidden property and is taken by a
  second script, asked every 0.15 s for up to 20 s, as base64 (at most 50 MB). When the page may
  not fetch it (another site's file without its permission), Latchkey fetches the address
  itself (`URLSession`, ephemeral, Safari's user agent and Safari's cookies, at most 500 MB).
  The name is the server's (`Content-Disposition`, RFC 6266 `filename*` first), else the link's
  `download` name, else the address's last part, else "download", with the extension of the
  type when it has none; cleaned of folders, control characters, and a leading dot, at most 200
  characters. The file is created new in `~/Downloads` ("name 2.pdf" when taken, never over
  another file) and marked `com.apple.quarantine`, as Safari's downloads are. The answer gives
  the path and says to read it with `files_read`. A site's error status (400 and up) saves
  nothing.
- **Pictures without the screen** (FR-439): `browser_screenshot` captures the screen as before
  when it can; when it can't (no screen permission, `ScreenCheck` says locked, asleep, or no
  screen) or the Owner can see the window (FR-423), one page script copies the page as it is
  (its markup with what fields hold, checked and chosen options, canvases as pictures, pictures'
  current sources; password fields as dots; the page's scripts removed and forbidden by a
  `script-src 'none'` policy; at most 8 MB), and Latchkey's own browser (D7, with scripts off,
  the window's size, Safari's cookies so pictures load) draws it at the page's scroll position
  (`takeSnapshot`). A page Safari lets no script into is loaded fresh from its address instead,
  as before. The answer says the picture is drawn, not captured. While the Mac is locked and
  Claude works in its own page, Latchkey's own browser draws that page, as before.

## D11. Claude's pages in Latchkey's own browser, by name, with dialogs Claude answers (2026-11-15)

Serves FR-443 (amended), FR-444 to FR-451. Seen 2026-11-15 on Target: a "Remove item?" confirm
came after Claude's click had returned, so Safari's tab got Cancel or, once the page had its own
dialog functions back, waited on a dialog no one could see; and two other chats loaded their
pages (a menu, a complaint form) over the cart in Claude's one tab. the maintainer's choices are in
`docs/decisions.md` (2026-11-15); the options weighed are in `research.md` ("Pages by name and
dialogs Claude answers").

- **Pages** (FR-444 to FR-446): `OwnPages` (main actor, one for the app) holds Claude's pages:
  name → a `LockedBrowser` (D7: off-screen `WKWebView`, its own memory-only cookie store, Safari's
  cookies taken again before every address Claude opens), and when each was last used. A name is
  "p" and four characters from `abcdefghjkmnpqrstuvwxyz23456789` (no look-alikes), random, unique
  among open pages, so a chat doesn't hit another's page by accident. `browser_read` with a url
  and no `page` makes a new page (refused with the list when 10 are open); with `page`, the
  address loads in that page. Every other call names its page with `page`, or, with none, uses
  the one page open; with none open, Claude is told to open one; with several, the call does
  nothing and answers the list (name, title, address, as website text). The minute timer that
  closes Claude's idle Safari tab (D2, D6) also closes pages unused for 30 minutes; a restart
  forgets all of them (FR-421). Each answer begins with FR-443's line, which names the page and
  says to pass it.
- **Where a call goes** (FR-447): a call that names an Owner's tab (`tab`) goes to Safari through
  D8 (a tab already picked with that reference keeps its pick and its guard; another one is
  picked); a call that names none goes to Claude's page. The browser tools set which, for the
  one call, in task-local values (`BrowserCapability.Asked`), so concurrent calls of different
  chats can't change each other's. Safari's own-tab code (D2, D6) stays only to close a tab or
  window an earlier version opened, by its idle rule; nothing opens one now. The Settings choice
  "Claude Opens Pages In" is removed.
- **Dialogs held for Claude** (FR-448, FR-449): WebKit hands each alert, confirm, and prompt to
  Latchkey's delegate with a reply to give later. An alert is answered at once and noted, as
  before. A confirm or prompt with no answer given in advance (FR-450) is held: Latchkey keeps
  the reply, and a script of Latchkey's that was running in the page (it can't finish while the
  page waits) is answered at once with the dialog instead of its result (its late result is
  dropped); a script that would start while one is held isn't started. A wait for a page to
  settle after a click ends when a dialog is held. The answer, not marked as an error, quotes
  the dialog (website text) and says how to answer: `browser_act` with `action: dialog`, `page`,
  and `confirm` true (OK) or false (Cancel), or `prompt_text`. Answering gives the reply, waits
  for the page to settle, and answers with the page (or the next dialog). A held dialog gets
  Cancel after 5 minutes (a timer per dialog), and before another address loads or the page
  closes; Claude is told at its next call on that page. Options weighed: answering confirms in
  advance only (before), holding alerts too (one possible answer: dismissing loses nothing).
- **Files** (FR-452): the navigation delegate's response check stops a main-frame load whose
  type WebKit can't show, or that is a PDF (an off-screen view never finished loading one, live
  check 2026-11-15), and keeps its address and type: the answer at once says it is a file and to
  save it with `download`; no script runs in that page; saving the page fetches the address
  itself (D10, with Safari's cookies). WebKit's own stop of such a load (error 102) counts as a
  file too, and WebKit's word of a load counts only for the load Latchkey waits for (a late
  error of an earlier one had ended or failed the next). Options weighed: letting WebKit show PDFs (needs a window,
  which would disturb the Owner), a longer wait (still a timeout), fetching every PDF at once
  (a download Claude didn't ask for).
- **Cookies per site** (FR-441, 2026-11-15): all of Claude's pages share one memory-only cookie
  store (`OwnPages`; dropped when every page closes at once), and a page takes Safari's cookies
  for a site (the cookies whose domain covers the host) when it goes there: before Claude's url
  loads (Safari's copy wins), and in the navigation-action check for any other site it goes to
  (a click, a redirect, a frame: only cookies the store lacks, so nothing changes under a form).
  The cookies are set all at once. Measured 2026-11-15: 3,500 cookies into a new store took 145 s
  one after another, 106 s all at once; since every new page copied them all, pages, pictures,
  and a PDF timed out in the live checks. Options weighed: one full copy per app run (still 100 s
  for the first page), copying in the background (pages signed out until it ends).
- **Answers given in advance** (FR-450): `DialogAnswer.confirm` is now optional (absent: not
  given). In Latchkey's own browser an answer given stays good for 5 s after the action returns,
  for that page only; in the Owner's Safari tabs it ends with the action, as D9 says.
- **Testing**: real WebKit views in unit tests (no network): a confirm after a click is held and
  told, answered OK and Cancel, given Cancel after the time limit (shortened in tests), and
  answered in advance up to 5 s after; two pages opened without names stay apart; naming,
  refusing with the list, the limit of 10, idle closing, and routing a call that names a tab to
  Safari (the stand-in).

## D12. Sign-in cookies in Latchkey's log (FR-453, FR-454, 2026-11-15)

`CookieWatch` (App/Browser/CookieWatch.swift) is made with the cookie store Claude's pages share
(`OwnPages`) and dropped with it. `LockedBrowser.takeSafarisCookies` hands it the cookies each
copy set and the age of Safari's cookie file (`SafariCookies.fileAge`, its modification date);
it writes one line. As a `WKHTTPCookieStoreObserver` it looks at the store 0.3 s after a change
(changes made together are one look), compares the sign-in cookies with those last seen, and
writes one line per site. Lines go to the new event category `browser`, so they are kept in the
activity log, shown in the Activity window ("Browser Sign-Ins"), and returned by `latchkey_log`
(category `browser`). A sign-in cookie is one that is HttpOnly or named for a token (research,
"Sign-outs from Safari"). Site names and cookie names go to macOS's log in public; values never
leave the store.

## D13. Signed-in sites in Safari while unlocked (FR-455 to FR-459, 2026-11-15)

`OwnPages` holds each page as `.own(LockedBrowser)` or `.safari(SafariBrowser)`. A Safari page
has a `SafariBrowser` of its own (`sibling()`: the same script runners and limits), so pages of
different chats never share a picked tab, and the owner's tabs keep theirs. `openTab` makes a
tab at the end of the front browser window (`make new tab at end of tabs`, which leaves the
current tab as it is), picks it with a new mark, and waits for the page like any navigation of
Claude's (the tab is taken unmarked while it shows the address it is loading); `load` loads an
address in it (`Script.tabLoad`, guarded like every action). `browser_open` decides: a page the
call names that is a Safari page loads there; otherwise, while unlocked and `signedIn(host)`
(a sign-in cookie of `CookieWatch.isSignIn` lasting over a day in Safari's file), a Safari page;
else Latchkey's own browser. `BrowserTools.asked` resolves the page name: for a Safari page it
sets `Asked.safari` and `Asked.safariName`, `route` then answers nil, and every handler's Safari
calls go through `here(browser)`, the page's driver. `LockedBrowser` takes Safari's cookies only
when `mayCopy()` (from `OwnPages`: locked), which also marks the store as holding copies; the
next call after unlock removes the store's cookies (`removeData`) and the pages' taken sites.
A picture drawn in Latchkey's own browser (FR-439) copies only while locked too. Not chosen: a
setting, or Claude choosing the browser per page (the maintainer's rule decides from the sign-in itself).

## D14. The background browser by default, Safari to watch, and pages' own saves (FR-474 to FR-477, 2026-11-24)

Serves FR-474 to FR-477 (problem reports 2026-11-24; the maintainer's answers in the spec). `browser_open`
no longer reads Safari's sign-in cookies (`OwnPages.signedIn` and `inSafari` are gone): it opens
a Safari page (D13's `openTab`) only when the call has `show_in_safari` and `isLocked()` is false;
while locked it opens Latchkey's own page with a note. The public page tool is `browser_look`
(the internal operation keeps its name `browser_read`); every text Claude reads names
`browser_look`.

`LockedBrowser` is also a `WKDownloadDelegate`. The navigation-action check answers `.download`
for an action WebKit marks `shouldPerformDownload` (a link with `download`), and the response
check answers `.download` for a main-frame attachment (`Content-Disposition: attachment`) or a
type WebKit can't show (not a PDF, which stays FR-452's file page), both only while `mayDownload`:
during Claude's action (`acting`) or within `downloadWindow` (5 s) after it ends (`end()` sets
`actedUntil`; opening a page clears it). Else the action is cancelled with a note. The
destination is `BrowserDownloads.free(name)` in Downloads, the name from
`BrowserDownloads.name` (disposition, then WebKit's suggested name). WebKit writes to a staging
file `Downloads/.latchkey-saving-<UUID>.part`; on finish it is moved to a free name
(`BrowserDownloads.move`, retrying when a name is taken meanwhile) and quarantined; on failure or
stop only the staging file is removed (also in `cancel`'s completion), and staging files over an
hour old are swept at the next save. At most 5 saves per action (`savesPerAction`), from the main
frame or a frame of the page's own host; the rest are refused and counted. A watcher (every
100 ms) stops saves past 500 MB together (`directLimit`) or 10 minutes; closing the page stops
them. A load the response check turned into a save ends with WebKit's 102, which is then not
FR-452's file page (`loadBecameSave`), and `click`'s fallback load is skipped once the click
started a save. Notes (at most 5, plus refused and still-arriving lines) go to Claude through
`told`, under a header saying names in «» are the website's, after it waits up to 20 s for saves
started since the last action began. Security review of the diff (2026-11-24, a review subagent):
the double save and stuck file page, removing others' files via a raced name, no cap on saves,
page text in Latchkey's voice, waits on old saves, and the cap's overshoot were fixed as above.

Options weighed for where the save's outcome is told: (a) in the next answer through `told`,
after waiting for running saves (chosen: every answer from the page already goes there, and a
script's own answer is the script's value); (b) a wait inside each action for a save that may
start (rejected: a fixed wait for something that may never come, against
`.claude/rules/tool-design.md`); (c) a separate tool to list saves (rejected: one more step for
Claude, and the answer has the path anyway).

## D15. Real mouse and keyboard in Latchkey's own browser (FR-478 to FR-489, 2026-11-25)

Serves FR-478 to FR-486 and spec 013 FR-1377; options and why in research.md, "Real mouse and
keyboard (2026-11-25)".

- **Events.** `RealInput` (`macos/App/Browser/RealInput.swift`) makes AppKit events
  (`NSEvent.mouseEvent`, `NSEvent.keyEvent`) for the never-shown window (`LockedBrowser.holder`)
  and hands them straight to the page's `WKWebView` (`mouseMoved`, `mouseDown`, `mouseUp`,
  `keyDown`, `keyUp`, `performKeyEquivalent`, `insertText`), as WebKit's own tests do. Nothing
  goes through the window server, `NSApp.sendEvent` or `CGEvent` posting, so no other view, app
  or event monitor sees them (FR-478, FR-1377; Constitution IV). A point on the page is turned
  into the window's with the view's own `convert(_:to:)`. Characters map to a US keyboard's
  key codes and Shift; others go as `insertText` (FR-480). Key characters are never logged.
- **Focus (FR-483).** The holder is a window class of Latchkey's own (`HolderWindow`) that says
  it is the key window only while `active` is set; the view is its first responder from the
  start. `LockedBrowser.acting(_:)` sets it for the length of one call and tells WebKit with the
  window's became-key and resigned-key notifications for that window only. The window never
  becomes key for AppKit, never comes forward, and the app is never activated.
- **Where and what (FR-478, FR-479, FR-484).** A script in a world of Latchkey's own
  (`RealInput.world`, which the page's scripts can't change) finds the element by its
  reference, refuses lists, colour, date and time fields, scrolls it into view
  (`scrollIntoView`, block and inline "nearest", or centred when it doesn't fit), and answers the
  middle of its first box that shows, in the top page's coordinates (frames of the same site
  added in), and what `elementFromPoint` finds there: the element, something inside it, or
  another element (then named in the answer).
- **Waiting (FR-485).** A user script in the same world, in every frame, posts each trusted
  pointer-up, mouse-up, key-up and input event to a message handler only that world has
  (`InputSignal`), with the element each character went into and whether the page took the
  key. Keys go one after the other (WebKit keeps them in order); before a step that isn't a
  key (text, a script, a click) and at the end, Latchkey waits until the page took every key
  sent, at most 10 s (`RealInput.stepLimit`, `settle`), looking only at what it was told: asking the page after every key
  kept a busy Mac busier (GitHub's runner, 2026-11-25). A page that never gets the event (a
  disabled button takes none) costs that wait once and the answer goes on. Nothing is decided
  from the page's own scripts' output.
- **Typing (FR-480).** Click the field; Select All (`selectAll(_:)`, the Edit menu's action)
  when the field holds something; one key per character, waiting per key; submit is Enter.
- **Keys (FR-481).** A field Claude names is clicked; a button or link gets the focus as Tab
  gives it (`focus()` in Latchkey's world; the keys after it are real). Before each key the world
  says what has the focus: a one-line list there refuses arrows, space and Enter (FR-484).
  Cmd+A: the key events, then `selectAll(_:)` unless the page cancelled the keydown (the world's
  listener notes `defaultPrevented`). Cmd+C, X and V are refused.
- **Hover (FR-482).** Scroll into view, then two pointer moves (just outside, then the middle),
  each handed to the owner of the view's tracking area for pointer moves, as macOS hands it: a
  WKWebView drops a move handed to the view itself (WebKit's `WKMouseTrackingObserver` takes
  them, so as not to count one twice; found 2026-11-25 with the hover diagnostic on GitHub's
  runner). The answer counts what became visible, as before.
- **Sign-in (spec 013 FR-1377).** `LockedBrowser.fillReal` runs the sign-in checks of
  `fillField` unchanged (`SignInScripts.fillPlan`: the site, the field kind, the code boxes) in
  the sign-in world, which answers the fields to type into, in order. For each: a real click,
  a check that it has the focus, Select All and Backspace if it holds something, then per
  character a check that the focus is still on it (for a code typed into one field, the page's
  next code box after it may take over, FR-1372) and the key. A focus anywhere else stops the
  typing; `clearSignIn` empties what was typed. The fields typed are kept in the world's
  `__latchkeyFilled` as before. The paste fallback for code boxes stays a script (pasting for
  real would put the code on the Owner's clipboard). The press is `click` (D15 above).
- **Gestures (FR-489, security review 2026-11-25).** A user script in the page's world, before
  its own, in every frame, makes `navigator.clipboard` refuse and `execCommand` copy, cut and
  paste do nothing (`RealInput.noClipboard`); `setAllMediaPlaybackSuspended(true)` before each
  action; `NSPasteboard.general.changeCount` compared around it. `RealInput.allowedCommand`
  lists the Command shortcuts pressed. Every script a real action waits on is bounded
  (`LockedBrowser.bounded`, 10 s; logins_fill's typing 20 s in all), and each character is
  checked afterwards to have gone into the field, in a frame of the saved site as WebKit names
  the frame (`RealInput.lastTarget`): the very node, marked in Latchkey's input world
  (`markField`), told afresh for each key (a key without word stops the typing), and key counts
  start again with each action (second security review 2026-11-25).
- **Clickable (FR-486).** `PageScripts.read` adds, after the controls, elements whose own
  computed cursor is `pointer` while their parent's isn't, or that have an `onclick` of their
  own, visible, not in or holding a listed control, at most 100 of them and at most 3,000
  elements looked at; kind "clickable"; state from aria (as FR-465) and class names.
- **Safari (FR-487).** `PageScripts.type` gives each character keydown, keypress, beforeinput,
  the value, input and keyup; contenteditable as before through `insertText`, with the key events
  around it.

## Testing

A stand-in script runner answers like Safari: open, read (page JSON), click, type, missing
element, closed window, the JavaScript setting off, refused addresses (FR-409) both through
`browser_open` and through `browser_read` with a url. Tool list per level. The page script
itself is checked by running it in a WebKit view (`WKWebView`) on a fixed page in the tests,
including a form with filled-in secret fields whose values must not appear anywhere in the
answer (FR-410).

For a tab (D6), a stand-in Safari with windows and tabs records which tabs ran which script:
Claude's tab opens behind the Owner's, is found again after the Owner closes a tab before it, is
never replaced by an Owner's tab in its place (also at the same address), comes forward for a
screenshot and goes back (also when the shot fails), closes when idle (also after a restart), and
the setting switches between tab and window, an Owner's tab slides into Claude's place between
the survey and the action (for reading, opening, screenshot, and closing), Latchkey's own scripts
keep running past the navigation allowance, and a click goes to another site. The Owner's tabs
never run a script of Claude's, get the mark, load a page, close, or come forward.
`TabSurvey.pick` has its own table of cases; the mark is checked in a WebKit view. Every new
AppleScript compiles (`ScriptSyntaxTests`).

For the Owner's tabs (D8), the same stand-in Safari lists every window's tabs, picks one,
reads, clicks, types, runs a script, goes back, takes a picture, and closes it while the tab in
front stays in front; a tab that moved, closed, or was replaced between picking and acting is
left alone and Claude is told to list again; opening a page goes back to Claude's own tab;
30 minutes unused forgets the pick; while locked the list and a picked tab still go to Safari, and a silent Safari is said plainly. The tools' answers name the
tab and mark the list as the websites'.

The stand-in Safari times notes as real Safari does (2026-10-29): a link's and back's note never
arrives (the page is gone first), a button's arrives only to the acting script's wait, a
script's only in its own run. Tests: a same-site link, a link to another site (since
2026-11-01: the clicked link's address counts on any site), a button, and back keep the tab; a
note of another site and a script that navigates lose it; a note in the click script's own run
counts. The WebKit view checks the note taken in the script's own run, `null` on a page
without the note, and the addresses the click and back scripts answer. Paging: a page like
the Wikipedia article stays within Claude's result size and names the offset, and a url with
an offset reads from it.

The actions of D10 (2026-11-05) run on a page of their own in a WebKit view: keys send a
form, move the focus, clear a field, change a list, and reach the page's handlers; hover opens a
menu that opens on hover; the page and a part of it scroll; lists (one, several, one the page
builds) are chosen and a missing option names those there are; files go into a field, a hidden
field (one file only), and a drop place; a file the page made and a `data:` link are fetched,
taken once, and a too-big one refused; the picture copy keeps typed values and choices, never a
password, and no script. The same in Latchkey's own browser, and a copy drawn into a picture.
The tools: `browser_act` takes each action and records it; an unknown key, a missing file, and
a wrong direction are refused; a download is saved under the server's name in a test folder,
with the path in the answer, and a site's error or a too-big file saves nothing. Names, saving
never over another file, the quarantine mark, attachments, and the script file have their own
tests.

What only real Safari can show was checked by `macos/scripts/safari-check.sh` (retired
2026-11-26, spec 016 D5; its checks move to the sandbox Mac, `relay/e2e/sandbox-checks.md`): Latchkey's own
`SafariBrowser` against real Safari, in a window the check opens and closes, never touching
the Owner's: a same-site click keeps the tab and the new page reads (and back, and a second
click), a cross-site click keeps it (since 2026-11-01), a script's navigation loses it as
designed, a long page comes in
parts with a working offset, and (2026-11-03) another tab of the check's own window is listed,
picked, read, clicked, and closed while the tab in front stays in front. With
`LATCHKEY_READ_OWNER_TAB=1` it also lists the Owner's real tabs and reads one (reading only). It runs from a terminal that may control Safari, not from the
test host: the test host is its own app to macOS, and its first Apple Event to Safari opens an
Automation prompt, during which Safari answers no window or tab scripting from anyone (seen
2026-10-29: the prompt waited behind the locked screen and blocked every Safari script).

## Constitution check

| Article | Status |
|---|---|
| I. Outbound only | Pass |
| II. Fail fast | Pass: 25 s script deadline, 15 s page wait; a file saved through the page waits at most 20 s, one Latchkey fetches at most 20 s (and only when the page answered sooner) |
| III. Disabled means nonexistent | Pass |
| IV. Good macOS citizen | Pass: real events only into Latchkey's own never-shown view, never the screen or the pointer, the window counted as front only during Claude's call (D15); Apple Events with the Owner's consent; the Owner turns on Safari's setting; WebKit's public API while locked (Safari's cookie file is read under Full Disk Access; its format is undocumented) |
| V. Self-hostable | Pass |
| VI. Store the minimum | Pass: the window id, and for a tab its position, count, address, and token, deleted when it closes; the Owner's tab Claude works in, in memory only; while locked, a copy of Safari's cookies in memory only, dropped at unlock; a long page script (an attachment) in a 0600 file removed right after; saved files go to the Owner's Downloads, where he keeps them |
| VII. Test-first | Planned |
| VIII. Simplicity | Pass: AppleScript and a page script; no driver or extension; in Latchkey's own browser AppKit's own events handed to the view (D15) |
| IX. Open source | Pass |
