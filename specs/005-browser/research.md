# Research 005: Browser control

Done 2026-10-22 with 003, 004, 006.

## Options considered (the maintainer chose the Owner's real Safari)

- **Chrome with remote debugging**: since Chrome 136 the debugging switches are ignored for the
  default profile; only a separate profile can be driven.
  https://developer.chrome.com/blog/remote-debugging-port
- **Chrome extension** (as Playwright MCP Bridge): uses the real Chrome profile, but needs an
  extension in the Chrome Web Store. https://playwright.dev/mcp/configuration/browser-extension
- **Safari WebDriver** (`safaridriver`): separate automation windows, walled off from the
  user's browsing, history, and AutoFill; nothing persists.
  https://developer.apple.com/documentation/safari-developer-tools/webdriver
- **Safari through Apple Events** (chosen, the maintainer 2026-10-22): AppleScript opens windows and tabs
  and reads URLs and titles; `do JavaScript` runs script in a tab, so pages can be read and
  clicked with the Owner's logins. Requires "Allow JavaScript from Apple Events", which on
  macOS 26 is in Safari Settings → Developer (shown after "Show features for web developers" in
  Advanced), may ask for the Mac's password, and only the Owner can turn it on.
  https://developer.apple.com/forums/thread/836299
  Also needs Automation permission for Safari (setup asks, as for Notes and Messages).

## Limits

- Screenshots of a page need the screen on and unlocked and Screen Recording permission (spec
  006); reading and clicking through JavaScript don't.
- JavaScript clicks are not "real" user gestures: sites that demand one (some file pickers,
  pop-ups) won't respond. Computer control covers those when the screen is on.
- Web pages are written by others and are the most common place for prompt injection: every
  page's text is marked as the website's content, not instructions (spec 002 D6).

## Choices (low-level, Claude's)

- **Claude's window**: Latchkey opens a Safari window of its own and remembers its id; tools
  act on that window's tabs only, never on the Owner's other windows. If the Owner closes it,
  the next call opens a new one.
- **Reading a page**: one script returns title, URL, visible text (at most 40,000 characters,
  with `offset` to continue), and the page's links, buttons, and fields, each tagged with a
  short reference (`e12`) stored as a `data-latchkey` attribute so clicks find the same element.
- **Waiting**: after opening, going back, clicking, or submitting, wait until a *different*
  document has finished loading (its `performance.timeOrigin` changed and `readyState` is
  complete), at most 15 s; a click that doesn't navigate counts as done after 1.5 s. Waiting for
  `readyState` alone answered with the old page (live check 2026-10-23): the old page, or a new
  window's blank page, is already "complete".
- **Typing**: sets the field's value and fires `input` and `change` events, the way frameworks
  expect; `submit` presses Enter by submitting the field's form.
- **Scripts from Claude** (`browser_script`, Read & write level): runs Claude's own JavaScript in
  the tab; result as text. Passed as an argument, never pasted into the AppleScript.

## Claude's page as a tab in the Owner's window (2026-10-29)

the maintainer chose a tab in the Owner's window as the default, opened in the background, with a window of
its own as the other choice. Safari's scripting dictionary (`sdef /Applications/Safari.app`) gives
a tab only `index`, `URL`, `name`, `visible`, `source`, `text`, and a hidden `pid` (its web
content process): no id that lasts. How to know which tab is Claude's:

- **Position only**: breaks as soon as the Owner closes a tab to the left (Claude's tab moves) or
  closes Claude's tab (another slides into its place): Claude would read the Owner's tab. Rejected.
- **Address**: pages change their own address, and the Owner may have the same page open.
  Rejected on its own.
- **`window.name`**: lasts across pages in a tab, but WebKit clears it when a top-level page goes
  to another site (WebKit changeset 209076, 2016:
  https://lists.w3.org/Archives/Public/public-webappsec/2016Dec/0002.html). Rejected.
- **Web content process id**: changes when the tab goes to another site, and same-site tabs may
  share one. Rejected.
- **Position, count, and a mark on the page** (chosen): a random token set as a hidden property on
  Claude's page before every script. It survives the Owner's tabs moving, and is lost when the
  page changes; Claude's own navigation is covered by accepting the unmarked tab at its position
  while that navigation is recent, when the tab count is unchanged and the tab shows the address
  Claude loaded or its marked page said it was going to (plan D6). Anything less certain counts
  as lost: the tab is left alone and noted (FR-418). Cost: a page that navigates by itself between
  Claude's calls (a timed redirect) makes Latchkey lose its tab, which then stays open and is
  named in Left Behind. The check runs a one-line yes/no script in the tab at Claude's position
  and in tabs at Claude's address only; no other tab of the Owner's runs anything.
- **Deciding in Swift or in AppleScript**: in Swift (chosen), from a survey script that answers
  only yes/no flags per tab, so the decision is unit-tested; costs one more `osascript` per use
  (about 0.1 s). The acting script checks again (count, and mark or loading address), so tabs
  changing in between are caught.

Security review fixes (2026-10-29):

- **When does "Claude's page is loading" hold?** The first version used the time of Claude's last
  use, which every Apple Event refreshes (the survey included), so the allowance for an unmarked
  tab could stay open for ever and the mark could end up on an Owner's tab moved into Claude's
  place. Options: a fixed time after Claude's own navigation only (still accepts any tab in that
  time); that plus the tab showing the address Claude loaded (chosen); or no allowance at all
  (every click to another page would lose the tab). For clicks the address isn't known ahead:
  options were the link's href (misses buttons, forms, and script navigations), reading the
  unconfirmed tab's address in Swift (reads the Owner's tab), or the page's own Navigation API
  `navigate` event, noted by Claude's marked page (chosen; WebKit has it, checked in the WebKit
  view test). Redirects change the address: the common ones (to https, to www., a final /) are
  accepted as spellings; others lose the tab, which is safe and named in Left Behind.
- **Checking between survey and action**: the count alone missed a tab dragged into Claude's
  place. The acting script now repeats the mark check (or the loading-address check) itself,
  in one Apple Event with the action, so nothing happens in between.
- **The page's note of where it is going** (second finding): it was a page property, so a page in
  Claude's tab could write any address and, through a line break, add parts to the script's
  answer, and every script could restart the allowance. Options for keeping it: a page property
  (rejected), a property set from the AppleScript side (the page still sees and changes it), or a
  variable inside the listener's closure, read through a getter defined non-configurable and
  without a setter (chosen: page code can't write the variable or replace the getter once
  Latchkey's is there; Latchkey ignores a getter that is configurable, has a setter, or is
  enumerable). For the answer's shape: line breaks removed in the AppleScript plus the note
  JSON-encoded and checked as one web address in Swift (chosen), or the whole answer as JSON from
  AppleScript (AppleScript has no JSON encoder; more code for the same result). Limits: one note
  per action of Claude's, and the allowance's start set at most once per action. What remains: a
  page that installs an identical getter before Latchkey's first script, or that really goes to
  an address of its choosing, can still name the address, once per action; it still takes the
  Owner's tab sliding into Claude's place, with the same count, at that address, within 16 s,
  for Latchkey to use the wrong tab.

Other choices (Claude's): the new tab goes at the end of the front window (where Safari puts new
tabs; no current tab means a non-browser window, skipped); `new_tab` in a tab loads in Claude's
one tab rather than adding tabs to the Owner's window (FR-416: fewer of Claude's tabs to track
and close; Claude can still go back); a changed setting closes the old tab or window at the next
page rather than at once (nothing in progress is cut off, nothing is left open); the Left Behind
entries are recorded by the browser itself through a callback, so tab and window wording comes
from one place. Not verifiable without the real Safari (tests never touch it): that
`make new tab` leaves the current tab alone, and that a background tab draws in time for the
screenshot; both are standard Safari scripting behavior.

## Claude's window across restarts (2026-10-29)

A live check found that an update of Latchkey forgot Claude's Safari window, which then never
closed (FR-411). Where to keep the window's id: user defaults (tests would need a stand-in, and
other programs can write them), the activity log (encrypted and append-only, wrong shape for a
value that changes on every use), or a small JSON file in the support folder (chosen: plain,
private to the user, deleted once the window closes). Safari's window ids are only meaningful
while the same Safari runs, so the file also names Safari's process id and launch time, and a
mismatch means start fresh rather than risk closing one of the Owner's windows. The Owner's own
windows are never adopted.

A window Safari brings back after its own restart has a new id (the maintainer asked for it to close too,
2026-10-29). Ways to know it again: a mark set in the page (`window.name`, session storage),
which a cross-site navigation clears and Safari may not restore; the window's title, which is
the page's; or the addresses of its tabs, noted each minute (chosen). It is found only when
exactly one visible window has exactly those tabs; two matches, or none, leave every window
alone. The security review pointed out that adopting such a window would let Claude act in one
of the Owner's windows if the match were wrong, so it is only ever closed, after checking again
that it is still the one window with those tabs, and it is looked for only in the first 5
minutes after Safari starts, so a window the Owner opens later with the same tabs never counts. The remaining risk is closing an Owner's window
with exactly the same tabs while Claude's was not brought back; judged rare enough. Claude's tab
in the Owner's window (the default since 2026-10-29) can't be found this way, since the Owner's
restored tabs look the same; it is left alone and noted (FR-418), asking Safari only whether
some tab shows Claude's last address.

windows are never adopted; a window Safari restores after its own restart stays open.

Security review, third round (2026-10-29): the page's note of where it is going can be forged
by the page (the mark's token is on the page too, so no secret can tell Latchkey's getter from
the page's). So a note counts only for an address on the site of the page Claude's tab shows
(http or https, with or without www., the same port), and once a note opened the allowance it
can't move it forward until it closes, so interleaved calls can't keep it open. Cost: a click
that takes Claude's tab to another site loses the tab; it stays open, is named in Left Behind,
and Claude's next page opens in a fresh tab. Changed 2026-11-01 (the maintainer: the use case must
work): the address of the link Claude clicked, which Latchkey's own click script reads from the
link (not a note the page writes), counts on any site when it was the same before and after the
click (so a page's click handler can't name another site); the tab is still taken only at
Claude's position, with as many tabs as before, while it shows that address loading.
Fourth round (2026-10-29): the note is compared with the site Claude's tab showed before the
script ran, and only Claude's own click, typing, or back may open the allowance; a read or a
script of Claude's never does. What remains: a page can name one address on its own site per
click of Claude's, and using it against the Owner would still need an Owner's tab at that
address to slide into Claude's place, with the same tab count, within 16 s. Accepted.

## Real Safari check (2026-10-29)

The live check with app 0.8.47 (Claude's page a background tab in the Owner's window) found two
faults the stand-in Safari didn't show.

**A same-site click lost Claude's tab.** Reproduced with scripts against real Safari 27.0.1, in
a window opened for the purpose, timing the Navigation API `navigate` event with
`performance.now()`:

- A link (`a.click()` on a Wikipedia article link): the click script returned, then the page
  fired `beforeunload`, then `navigate` (`push`, the new address). The separate
  `do JavaScript` that took the note right after the click sometimes ran before the event (note
  empty, old page still marked) and sometimes after the new page had already replaced the old
  one (no note, no mark); 0.5 s later the tab showed the new page, unmarked. With no note and no
  mark, the next survey found no tab of Claude's: lost, as the Owner saw.
- `location.href = …` in a script: `navigate` fired during the script, but by the next
  `do JavaScript` Safari had replaced the page (new `timeOrigin`, no getter): the note was gone.
- `history.back()`: no `navigate` in the old page before it went; the page came back from
  Safari's back-forward cache with its mark (so back usually kept the tab, by luck).
- The stand-in delivered every note in the separate step, so its tests passed.

Options: (a) take the note in the same `do JavaScript` as the script (catches what fires during
the script: `location.href`, handlers that navigate); (b) the click script answers the address
of the link it clicked, read after the page's click handlers (Google and others rewrite links
on click), and the back script the address of the entry back goes to (`navigation.entries()`);
(c) the acting AppleScript asks again for the note for a short while after a click, typing, or
back (catches buttons and forms whose event comes after the script, while the old page is
still there); (d) accept any address on the same site for a while after Claude's click (no
note needed, but an Owner's tab at any address of that site sliding into Claude's place would
count: wider than the security review accepted). Chosen: (a), (b), and (c) together; (d)
rejected. All three are the page's word, like the note, and count only as notes do: an address
on the site Claude's tab showed, one per action, and only in Claude's click, typing, or back.
The wait asks every 0.05 s for up to about 0.6 s and stops at a note, at a page without
Latchkey's getter (`takeDestination` answers `null` there), or when the window's tab count
changed, so it runs only in Claude's tab as the guard found it. Cost: a click that doesn't go
anywhere takes about 0.6 s longer (the 1.5 s wait for a click that may navigate was already
there). What still loses the tab: a redirect other than the usual spellings (a search form
that redirects to an article), a page that navigates later by itself, a script of Claude's that
navigates (the fourth round's rule), and a link to another site.

**A long page came back in one piece.** The page script cut the text at 40,000 characters, but
the answer added the list of links, buttons, and fields: on the Wikipedia article, 400 links
(about 31,000 characters, most of it full `https://en.wikipedia.org/wiki/…` addresses), so
71,455 characters in all, over Claude's result size. The answer said only "read on with an
offset", not which, and compared JavaScript's length (UTF-16) with Swift's character count;
and `browser_read` with a url ignored an offset given with it (it opened the page from the
start). Options for fitting: page the links too (needs their place in the text; more code), cut
the list at a share of the answer and give the text the rest (chosen: 20,000 for the list, a
link on the page's own host shown by its path, those left out counted), or drop the list from
later parts (Claude loses the references it needs to click). The answer now names the offset
to read on from, positions count in UTF-16 as `offset` does, and a url with an offset reads from
the offset.

How it was checked: `macos/scripts/safari-check.sh` builds Latchkey's own `SafariBrowser` and
page scripts into a small program and runs them against real Safari from a terminal. A test in
the test host was tried first: the test host is its own app to macOS, and its first Apple Event
to Safari opened an Automation prompt; while that prompt waited (behind the locked screen),
Safari answered no window or tab scripting from any program.

## The Owner's tabs (2026-11-03)

the maintainer: "Claude needs to be able to access my tabs and windows just like its own." Low-level
choices (Claude's), each with the options weighed:

- **Naming a tab.** Safari's tabs have no id, only a position in a window; windows have an id
  that lasts while the window is open. Options: the window's place front to back and the tab's
  number (changes whenever the Owner clicks another window), the tab's address (two tabs can
  show the same page), or the window's id and the tab's number. Chosen: window id and tab
  number, written `4213.2` (one argument, like the `e12` element references). A bare number
  still works, meaning that tab of the window that holds Claude's page (the old meaning in a
  window of Claude's own), else of the front window.
- **Per call or remembered.** Options: every call names its tab (stateless, but a forgotten
  `tab` would click `e12` in another tab, where `e12` may mean something else), or picking a tab
  makes Claude work there until it opens a page or picks another (as switching tabs did in
  Claude's window). Chosen: remembered, and `browser_act` also takes `tab` so a call can say it
  outright; every answer names the tab it came from, so Claude always knows.
- **Knowing the tab again.** The same machinery as Claude's own tab (plan D6): the mark on its
  page, the survey, the guard in the acting script, the navigation rules. Kept rather than a
  simpler "same position and address" check, because the same-site and click rules are to apply
  to the Owner's tabs too, and because a tab that moved must not be clicked by mistake. One
  addition: a page Safari lets no script into (an empty new tab, Safari's own pages) can't carry
  the mark and could otherwise never be closed, so such a tab is known by the address it had
  when picked. A first version accepted the address Latchkey last saw in the tab instead; its
  test showed that a script of Claude's that sent the page elsewhere then kept the tab (the
  acting script reports the new address), against the rule for Claude's own tab, so the address
  is now fixed at the pick and used only for a page that couldn't be marked.
- **Losing it.** Claude's lost tab is a Left Behind entry (it may still be open, unused). A lost
  Owner's tab is the Owner's own tab: nothing to report there; Claude is told to list again.
- **While locked.** Seen 2026-11-01: Safari answered the first script while locked and then no
  more. Tried again 2026-11-03 at 21:20, the Mac locked: the tab list script (no page script)
  answered three times in a row at once (1 window, 3 tabs), and a page script
  (`document.readyState` in a tab) answered three times too. So the earlier stall isn't the
  rule; when it happens isn't known (perhaps the screen asleep). Options: refuse the Owner's
  tabs while locked (safe, but refuses what works), show the last list seen while unlocked
  (stale), load the tab's address in Latchkey's own browser (a fresh copy, not the tab: a form
  half filled in would be lost), or try Safari and say plainly when it doesn't answer. Chosen:
  try Safari (closest to "just like its own"), with the existing message on a timeout while
  locked; the cost of a stuck Safari is one call that waits 25 s. Claude's own page stays in
  Latchkey's own browser while locked, as before (FR-420). The same evening, still locked, the
  real Safari check (which opens windows of its own) first got its pages slow to load and then
  a window that took more than 25 s to appear, after which Safari answered no script, the list
  included, for a few minutes; by the next try the lock had ended and Safari answered again.
  So opening windows while locked seems to be what stalls Safari; the Owner's tabs are only
  read and acted on, never opened, by this change.

**Checked against real Safari (2026-11-03, `macos/scripts/safari-check.sh`, unlocked).** All
cases passed: the earlier ones (same-site click, a script's navigation lost as designed,
cross-site click, a long page in parts) and the new one, in the check's own window, whose first
tab played the Owner's: listed with the front tab and Claude's tab named, picked, read, a link
clicked, back, the tab in front still in front, closed, and Claude back in its own tab. With
`LATCHKEY_READ_OWNER_TAB=1`: the Owner's real Safari (1 window, 3 tabs) was listed, a tab behind
the front one was read (957 characters, 47 links and fields), and every window's front tab
stayed in front. The check script had stopped building since the screen and permission code
moved (it now compiles `App/Computer/Screen.swift` and a small stand-in for `Permissions`).
- **How long a pick lasts.** In memory only; forgotten at 30 minutes unused (the idle timer) and
  when Latchkey restarts, so a later conversation starts in Claude's own page.

## Keys, hover, scrolling, files, and pictures (2026-11-05)

the maintainer asked for "all the safari stuff": keys, hover, scrolling, lists, attaching files,
downloading, and pictures while the Mac is locked or its display off, all in the background tab
like the existing actions. Owner-level choices were his (do all of it; working functionality
outranks older limits); the options and low-level choices below are Claude's, least intrusive
first.

- **Clicks.** (a) `element.click()` alone (until 2026-11-16): a click event only, so pages
  that act on the press never responded (Gmail's "Create filter" ignored three tries, 2026-11-16).
  (b) Pointer and mouse over, down, and up at the element's centre, then `element.click()`
  (chosen, 2026-11-16): script events make no click of their own, so the page still gets
  one click; Gmail's filter was created this way while the Mac was locked. `isTrusted` stays
  false, so a page that checks it still needs computer control. (c) Native mouse events:
  move the Owner's pointer and need the screen; rejected for the same reasons as keys.
- **An element under another one.** Gmail draws its filter form twice, one copy exactly over
  the other; only the top copy answers, and the live check of 2026-11-16 clicked the one beneath.
  (a) Leave such elements out of the list: hides real controls behind small overlaps. (b) Mark
  them "(under another element)" and send a click on one to a copy with the same text that is
  on top at its centre, as a mouse would (chosen); anything else under it is clicked as before,
  so styled checkboxes drawn over their input still work. (c) Always click what is on top:
  could press an unrelated banner.
- **Reading a page that is still drawing itself.** A page's "finished loading" comes before an
  app like Gmail has drawn anything (the first read said "Loading...", 2026-11-16), and the
  before-and-after of a click compared a page still filling in. (a) A fixed wait: slow for
  every page, still too short for some. (b) Wait until nothing is added, removed, or rewritten
  in the page for one second, at most three (chosen): costs about a second per read; style and
  attribute changes don't count, so animations don't hold it up; skipped in the owner's Safari
  while locked, where Safari answers no script. (c) Wait for the network to go quiet: WebKit
  doesn't show a page's requests without private interfaces. A click that loads no new page now
  stops waiting for one after a second instead of five. Controls are compared by what they
  show, not their references.
- **Claude's scripts: await, errors, and pages that forbid eval (2026-11-16).** In Safari a
  script ran through the page's `eval`, which pages with a strict policy refuse (GitHub, Google
  Cloud console) and which can't `await`; in Latchkey's own browser errors came back as WebKit's
  "A JavaScript exception occurred". (a) Always splice Claude's code into the page script: no
  eval, but the last statement's value is lost and a syntax error breaks the whole script.
  (b) eval first, and spliced code in an async function when the code awaits or the page refused
  eval (chosen): Safari starts it in one script and collects its result in the next ones, as
  `do JavaScript` can't wait; Latchkey's own browser uses WebKit's `callAsyncJavaScript`. The
  code is tried as one expression, then with its last statement returned, then as written.
  Errors carry the page's own message. (c) Ask Claude to wrap its code: every agent would have to
  learn it.
- **A link whose handler cancels the click.** Latchkey's own browser goes to a clicked link's
  address itself when WebKit doesn't (seen live); it did so also when the page's handler had
  cancelled the click (`return false`), so a dead link changed the page. The click script now
  notes whether the click was cancelled, and a cancelled one is not followed.
- **A link that opens a new tab, in a tab of Claude's own (2026-11-17).** Costco's Orders &
  Returns opened in a new tab, which Latchkey counts as the owner's, so Claude's page was lost
  (feedback report). (a) Follow the new tab as Claude's: Safari doesn't say which tab a click
  opened. (b) In a tab Latchkey opened for Claude, a link with a new-tab target opens in the same
  tab: the click script sets the target to `_self` for the click and puts it back (chosen). In
  the owner's tabs, links do as the page says.
- **Listing tabs while locked.** Each script may wait 12 s while locked, and finding Claude's tab
  again after the list made it pass the relay's 30 s once (feedback report 2026-11-17); while
  locked the list marks the tab where it last was.
- **A click the page ignored.** Every click reads the page before and after; when the address,
  title, text, and controls are all the same, the answer says so first and names what to try
  next (2026-11-16: an agent took three ignored clicks for a page that can't be clicked while
  locked, as the tool's own wording sent a page that ignores script input to computer control).
- **Keys.** (a) Keyboard events dispatched in the page by a script, with what the browser
  would do by default done by the script where the page didn't take the key (chosen): runs in
  a background tab, in the Owner's tabs, and in Latchkey's own browser while locked; a page
  sees `isTrusted` false, so the rare page that checks it (some games, a few banking widgets)
  ignores the keys, and Command shortcuts that are Safari's own (Command-L, Command-T) aren't
  Safari's then. (b) `CGEvent.postToPid` to Safari: real keys, but Safari sends them to its key
  window's front tab, which is the Owner's, needs Accessibility, and does nothing while locked;
  not tried, as it would type into whatever the Owner has in front. (c) System Events
  `keystroke`: brings Safari forward; rejected without trying for the same reason. Computer
  control (spec 006) stays the way for a page that needs real keys.
- **Hover.** (a) Pointer and mouse events at the element's middle (chosen): opens menus driven
  by `mouseenter`/`mouseover` scripts, which is most of them. A menu that opens only by CSS
  `:hover` can't be opened by any script (the state belongs to the real pointer); the answer
  says nothing new shows and that clicking often works. (b) Moving the real pointer: needs the
  tab in front and the screen; rejected (computer control already does it).
- **Scrolling.** A wheel event first, then the nearest part that scrolls (chosen); the answer
  says where it is. Reading a page lists up to 20 parts that scroll on their own, so Claude has
  a reference to scroll inside; looking at every `div` and the like costs about as much as
  listing links (one layout already done).
- **Lists.** A `select`'s value with input and change (as typing into a list already did, now
  also several options at once), and for lists a page builds itself, a click on the opener and
  on the item whose text matches. Reading lists combo boxes, list boxes, menus, and
  `aria-haspopup` elements so Claude can name them.
- **Attaching files.** (a) A `DataTransfer` of `File`s built in the page from the file's bytes,
  set as the file field's `files`, then input and change (chosen): exactly what a page sees when
  the Owner picks a file, works in a background tab and while locked, and the same objects make
  a drop on a drop place. (b) Clicking the field and answering Safari's open panel through
  Accessibility: real, but the panel is a sheet of the front tab (the tab has to come forward),
  needs the screen and the Mac unlocked; rejected. (c) WebDriver (`safaridriver`): its own
  automation window, without the Owner's tabs, and it needs "Allow Remote Automation";
  rejected. The bytes travel as base64 in the page script; a script longer than 200 KB goes
  through a file only the Owner's account can read, which the AppleScript reads (macOS allows
  about 1 MB for all of a program's arguments). Limit 30 MB together. Reading lists hidden
  file fields too, since most sites hide theirs behind a styled button.
- **Saving files.** (a) `fetch` in the page, with its cookies and session, handed over as
  base64 by a second script (chosen): gets what the page's own link would, also files the page
  made itself (`blob:`, `data:`), in the background, locked included; at most 50 MB. (b)
  Latchkey fetching the address itself with Safari's cookies (`URLSession`): for a file the page
  may not fetch (another site's without its permission); kept as the fallback (500 MB). (c)
  Letting Safari download it (a click on a `download` link): Safari asks per site whether to
  allow downloads, in the front tab, and the saved name isn't known to the script; not tried.
  The file is written new (never over another), named as the server says, else the link, else
  the address, cleaned so it can't leave Downloads or hide itself, and marked with
  `com.apple.quarantine` as Safari's downloads are, so Gatekeeper checks it before it opens.
- **Pictures without the screen.** Tried 2026-11-05 with the Mac locked: `screencapture -l` of
  a Safari window answered "could not create image from window", so no capture of Safari's
  window is possible while locked (ScreenCaptureKit gives the same; Latchkey never gets around
  the lock, spec 001 FR-661). Options: (a) a copy of the page as it is (markup, what fields
  hold, what is chosen, canvases, current picture sources; scripts removed and forbidden;
  passwords as dots) drawn by a WebKit view of Latchkey's own at the window's size and the
  page's scroll position (chosen): a background tab, the Owner's tab, locked, display asleep,
  and lid closed alike, and it keeps what Claude typed; videos, other sites' frames, and some
  effects may be missing, which the answer says. (b) The same address loaded afresh in
  Latchkey's own browser (FR-423 until now): loses what the page holds now; kept for pages
  Safari lets no script into (PDFs, Safari's own pages). (c) Waking the display or unlocking:
  never (FR-661). The copy is also used when the Owner can see the window (FR-423), where
  bringing Claude's tab forward would show in front of him.


## Pages by name and dialogs Claude answers (2026-11-15)

Seen on Target, 2026-11-15: Claude's "Remove item?" stalled in its background Safari tab, and two
other chats loaded a menu and a complaint form over the cart in Claude's one tab.

- **Why a Safari tab can't ask Claude** (D9's findings): a page waiting on its dialog answers no
  script, and Accessibility shows no sheet for a background tab's dialog, so Latchkey can neither
  read nor answer it without bringing the tab forward. Latchkey's own answers in the page must
  return at once (alert, confirm, and prompt are synchronous), so they can't wait for Claude.
  WebKit's `WKUIDelegate` gets every dialog with a reply to give later: only Latchkey's own
  browser can hold one for Claude.
- **Telling chats apart**: Claude's apps don't say which chat a call comes from. Developers report
  that claude.ai sends every chat of an account over one MCP session
  (https://github.com/anthropics/claude-ai-mcp/issues/539,
  https://github.com/anthropics/claude-code/issues/79241), and ask for a conversation identifier
  (https://github.com/anthropics/claude-code/issues/41836); the stateless protocol of 2026-07-28
  drops sessions altogether. Only Claude Code has one session per conversation. So pages are told
  apart by a name Claude carries in its own context.
- **Names** (decided by Claude, low-level): counting p1, p2 (after a restart p1 would be a new
  page another chat may still name), a long random id (costs Claude tokens in every call), or four
  random characters from an alphabet without look-alikes (about 24 million names; chosen).
- **Limit** (decided by Claude): 10 pages at once, the eleventh refused (closing the one unused
  longest would lose another chat's page, the thing being fixed). Each page is its own view and
  cookie store (tens of MB each).
- **Alerts** (decided by Claude): dismissed at once and told, as before, rather than held: an alert
  has one answer, so holding it would only stop the page.


## Sign-outs from Safari (2026-11-15)

the maintainer, 2026-11-15: Safari was signed out of Target, twice, after Claude's pages had opened Target
in Latchkey's own browser (where all of Claude's pages are since 0.8.158 that day). Measured the
same evening, through Latchkey's tools, token times and status codes only:

- Safari's live Target sign-in: an `idToken` (a JWT in a cookie scripts can read) issued
  02:55:19 UTC, valid 4 hours; Target's profile service (`api.target.com/guest_profile_details`)
  answered Safari 200.
- The copy Claude's new page got from Safari's cookie file: an `idToken` issued **02:50:59**,
  valid 24 hours, the sign-in Safari had already renewed at 02:55. **Safari's cookie file lags
  what Safari holds in memory**, so a copy can carry tokens Safari has already replaced.
- The stale copy was still accepted (profile 200). While loading, the page called only
  `gsp.target.com/gsp/oauth_validations/v3/token_validations`; no renewal was seen.
- Not yet seen: whether a copy's renewal with an already-used refresh token is what ends Safari's
  sign-in (refresh-token rotation with reuse detection would do that), or Target ending a
  sign-in used from two browsers some other way (its `_px*` cookies are tied to the browser).
  Nothing recorded what Claude's pages did with cookies, hence FR-453 and FR-454.

Choices for the log (decided by Claude, low-level):
- **Which cookies are sign-in cookies**: (a) every cookie (Target alone changes analytics and
  other non-sign-in cookies every few seconds: the log would fill); (b) names matching a list of
  words (session, sid, auth, login: matches analytics cookies like `kampyleUserSession`); (c)
  HttpOnly, which only a server can set and page scripts' cookies can't be, plus any name
  containing "token", for sites whose ID token scripts read. Chosen: (c).
- **Where**: macOS's log alone (gone within hours, FR-633's reason for the activity log); the
  activity log as a `browser` event, public in macOS's log so `latchkey_log` returns it (chosen:
  site and cookie names, like page addresses, are no secret; values never leave the store).
- **When to look**: after each change notification (one look per cookie set: dozens a page), or
  0.3 s after the first of a burst (chosen).

Same evening, also found: Claude's pages in Latchkey's own browser are in no window, so WebKit
treats them as hidden (`document.visibilityState` "hidden", no `requestAnimationFrame`, no
IntersectionObserver, timers slowed to once a second). Target's search never asked for its
results there. Tried in a separate program: a window ordered in off every screen, and
`WKPreferences.inactiveSchedulingPolicy = .none`, leave the page hidden; only WebKit's
undocumented `_setWindowOcclusionDetectionEnabled:` made it visible. the maintainer, 2026-11-15: "public
only", so that is not used.

Found later the same evening (2026-11-15 19:23 to 19:35, Latchkey's log, category `browser`),
the cause: at 19:23:57 Claude's page copied Target's `refreshToken` from Safari's file; at
19:23:58 Target replaced it there and issued `accessToken`, `idToken`, and `egsSessionId`: the
copy redeemed Safari's refresh token, and Target rotates refresh tokens. At 19:24:24 and 19:30:28
Latchkey put Safari's old one back over the new one ("Safari's copy wins", FR-441). From 19:30:28
Safari's file held no Target sign-in, and at 19:35:33 Target began a new `login-session` in
Claude's page: both were signed out, as refresh-token reuse detection does. No copy can avoid
this, and nothing public writes cookies into Safari, so while unlocked signed-in sites open in
Safari itself (FR-455) and nothing is copied (FR-456); while locked, the maintainer accepts the sign-outs
(FR-457). Choices (decided by Claude, low-level): "signed in" is a sign-in cookie (HttpOnly or
named for a token) lasting over a day in Safari's file: reading a site as signed in when it
isn't only opens a Safari tab, which is safe; the other way Claude can move the page with
sign_in_again (FR-459).

## The locked tab list past 30 s (2026-11-17)

The first tab list while locked sometimes passed the relay's 30 s; a retry answered at once. The script runner's 12 s limit only began after the Automation permission check, which had none: `AEDeterminePermissionToAutomateTarget` may wait on the target app, and when it gave no clear answer Latchkey opened Safari and asked up to 20 more times. Options: (a) cache the permission for a while (hides a permission the owner turns off); (b) skip the check while locked (a script could then raise the Automation question behind the lock, which stalls Safari scripting: see the gotcha of 2026-10-29); (c) give the check and the script one shared limit. Chosen: (c), with a log line when the check is slow or doesn't answer.

## A page's window in Latchkey's own browser (2026-11-22)

Bank A let the sign-in through in a Safari tab of Claude's, but in Latchkey's own browser it logged
the session out right after its texted code was entered. A probe of both (the same script in each)
showed what differs: in Latchkey's browser `outerWidth` and `outerHeight` were 0 and `screenY` was
the screen's height, a well-known sign of an automated browser; `window.safari`, `ApplePaySession`,
and `navigator.mediaDevices` were missing; the user agent, plugins, languages, screen, time zone,
and visibility (hidden, as in a background Safari tab) were the same. the maintainer asked to make the
background browser "more real so this legitimate use case can work. don't do anything malicious".
Options tried with a stand-alone WebKit program: (a) the view in a window never put on screen:
still 0×0; (b) a transparent window on screen behind everything: still 0×0, and it would count
as a window of Latchkey's on the screen; (c) answering WebKit's own question for the page's
window (`_webView:getWindowFrameWithCompletionHandler:`, which WebKit asks of any UI delegate
that answers it, as Safari does; there is no public API for it): the page sees 1280×990 at the
top left, and there is no window at all. Chosen: (c), a window as big as the page plus Safari's
90-point toolbar, at the top left of the main screen's free area (FR-462). Rejected: stand-ins for
`window.safari` or Apple Pay (pretending to be Safari to a bank's fraud checks), and
`navigator.mediaDevices` (needs camera and microphone permission, whose questions would show on
the owner's screen). Whether Bank A then lets Latchkey's own browser through is checked live; sites
that still turn it away are signed in to in Safari while the Mac is unlocked (spec 013 FR-1369).

## Scripts with `return` (2026-11-22)

Claude wrote `return JSON.stringify(…)` without `await`; Safari's eval wrapper (and WebKit's
`evaluateJavaScript`) refuse a `return` outside a function. Options: (a) run it as written and,
on that SyntaxError, run it again as a function's body: the security review of the first version
found that a page can shape what a run gives, so a script that clicked could run twice; (b) a
parse check in the page (`if (false) { … }` through the page's eval): runs nothing of Claude's,
but in Safari it uses the page's own eval, which a page can replace; (c) JavaScriptCore's
`JSCheckScriptSyntax` in a context of Latchkey's own: invalid as a script, valid inside a
function, means a function's body. Chosen: (c); no page takes part, nothing runs, and the script
runs once (FR-463).

## Real mouse and keyboard (2026-11-25)

Why: the parent portal's role boxes (`div`s with React click handlers and the pointing-hand cursor) were
never listed, and its disabled LOGIN took no click; Latchkey's typing gave `input` before
`keydown` and no `keyup`, its clicks were `isTrusted: false`, and `document.hasFocus()` was
false (reproduced live 2026-11-25 on 0.8.243). the maintainer chose real events in Latchkey's own browser.

Ways to give a `WKWebView` real events, weighed:

| Option | For | Against | Chosen |
|---|---|---|---|
| `NSEvent` made by Latchkey, handed to the view's `mouseDown:`/`keyDown:` | Public AppKit; what WebKit's own tests do (`TestWKWebView`); WebKit turns them into trusted DOM events with the browser's own default actions; nothing leaves the process | WebKit's queue of mouse events means a later script can run before an event is handled (needs a wait) | Yes |
| `window.sendEvent` | Same events | Hit-testing through a window that ignores the mouse; local event monitors would see key characters | No |
| `CGEvent.postToPid` to Latchkey | Real system events | Goes through the window server to the app's key window, which isn't ours; the Owner's other windows of Latchkey (Settings) could get them; monitors see them | No |
| WebKit's testing calls (`_doAfterProcessingAllPendingMouseEvents:`) for the wait | Exact | Private, mouse only | No: counts in a world of Latchkey's own instead |

Focus: WebKit counts a view focused when it is its window's first responder and the window says
it is key (`isKeyWindow`, read when the window's key notifications come). A window class whose
`isKeyWindow` is true does that without the window becoming key or the app activating
(WebKit's `TestWKWebViewHostWindow` does the same). Kept on only during Claude's calls:
WebKit turns on secure keyboard entry (`EnableSecureEventInput`, system-wide) while a password
field has the focus in a key window, so a sign-in page that focuses its password field by itself
would have kept it on for the Owner's whole Mac for up to 30 minutes.

What a human can't do in a hidden window, and what Latchkey does instead: a list's menu (an
`NSMenu` that tracks until answered, blocking Latchkey's main thread), a colour field's panel
(on the Owner's screen), and a date field's picker (a window of its own) aren't opened; Claude
uses select (the page's own change of choice) or types into a date field. Copy, cut and paste
would use the Owner's clipboard: refused; the paste fallback for code boxes stays a script.

Scrolling into view stays `scrollIntoView` (what the browser does when the focus moves to an
element); wheel events for it would add a smooth-scroll wait for nothing a page can tell apart.
Scrolling itself (FR-435) is unchanged.

Waiting for the page: a user script in `RealInput.world` sees trusted `pointerup`, `mouseup`,
`keyup` and `input` events (capture, on the window, added before the page's own scripts) and
posts each to a message handler added to that world only; Latchkey waits on those counts, at
most 5 s a step. Options weighed: fixed sleeps (slow, and still wrong on a busy page); asking
the page for its counts every few milliseconds (first version: on GitHub's busy runner each
question took seconds and the questions themselves added load, so typing stopped early); the
message handler (chosen: nothing runs in the page, and the frame's host comes from WebKit).

Latchkey's side of that wait (2026-11-25): it first looked at the counts every 5 ms. Measured on
GitHub's macOS 26 runner the same day: alone, a page answers a script in 0 to 14 ms and "Café"
types in order; among the ~70 pages of the browser and sign-in tests in one test program, a key's
release reached the page 0.4 to 0.75 s after its press (sent 15 ms apart) and a click took 18 s,
because every page shares the program's one main thread. Options: look less often (still work
while nothing happens, and later answers); a continuation per wait, resumed by the message
handler when its count is reached and by a timer at the limit (chosen: nothing runs while
waiting); running the tests one at a time only (hides the cost for an app with several pages;
chosen as well, for the runner, the maintainer 2026-11-25).

Keys: US-layout virtual key codes (`kVK_ANSI_*`), characters as the keyboard gives them
(`\r` for Enter, `\u{7F}` for Backspace, the function-key characters for arrows, Home, End,
Page Up and Down, Delete), Shift for upper case and the shifted symbols. Input methods: an
input method the Owner has chosen (Japanese, Chinese) could take the keys; Latchkey's own
pages are typed with a US keyboard's events and, when that shows as a problem, it is a bug to
fix (not seen yet).

### What GitHub's macOS 26 runner showed (2026-11-25)

Found with instrumentation in CI (the maintainer: "if you can't see the issue you're missing
instrumentation"), each fixed in pull request #54:

- Hover: a pointer move handed to the WKWebView reached no page, whatever else was tried (the
  window's own sendEvent, accepting moves, an entered event, the window on the screen's area).
  On the screen, a move arrived at the runner's real cursor: WebKit takes moves only from its
  tracking area's owner. Latchkey now hands them there.
- Lists (`select`) had no name: that WebKit gives a list no text of its own. The list's name now
  comes from its options.
- A cookie a page's script sets wasn't announced to Latchkey's cookie watcher: the store is now
  looked at after each of Claude's actions too.
- logins_fill's mark: test pages (and sites that clone elements) carry one reference on two
  elements. The fields a fill checked now carry that fill's own token; a field moved to gets a
  reference of its own when its reference isn't unique.
- Enter in a form of several fields without a send button sends nothing in a browser (no
  implicit submission); the keys test now checks the keys arrived, as a person's would.

## Focused before the first event (2026-11-27)

A sign-in page's Authorize button refused every real click with "Too soon. Wait, then press
again." while the Mac was locked (problem report, 0.8.252). The page was focused only from the
start of Claude's call (FR-483), a few tens of milliseconds before the press; waiting between
calls didn't help, since the page is blurred between them. Options weighed:

- Keep the page focused between calls: FR-483's reason stands (a focused password field turns on
  secure keyboard entry for the whole Mac).
- Slower pointer moves before the press: a person's pointer does take longer, but the report's
  hover and 2 s wait before the click didn't help, so the guard times from the focus.
- Focus first and let at least 1 s pass before the first event of a call (chosen, FR-483a): what a
  person's window looks like to the page. 1 s is Firefox's delay for clicks on a window that just
  came forward (`security.dialog_enable_delay`); Chrome's similar guards use 500 ms. Cost: up to
  1 s more per acting call (settling the earlier keys and pausing media count towards it); the
  page's media is paused again after the lead, and the keys of the action are counted from there.
