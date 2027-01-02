# Browser control: requirements

Spec 005. The how is in [the design](../design/browser.md), each decision in [the ADRs](../adr/README.md) of plan 005.
Each requirement is one `- **ID**` item ending `[verified]` (a test carries
`Validates: <ID>`) or `unverified: <why>`. Withdrawn requirements are kept, undeclared, at
the end as the record. Some items still carry dated notes of how they came to be; the
requirement is the sentence they qualify.

Status: Approved to build without a review stop (decided 2026-10-22); the maintainer reviews at the end.
Scope: The AI uses the Owner's Safari on the Mac, with the Owner's logins: opens pages, reads
them, follows links, fills in and submits forms, in its own tab and, since 2026-11-03, in any of
the Owner's tabs and windows (decided: "Claude needs to be able to access my tabs and windows just
like its own").
Out of scope: other browsers (the maintainer chose Safari, 2026-10-22); clicks, keys, and hovering that
need a real mouse or keyboard (computer control, spec 006).

## Problem

Many sites have no API and no connector, and the Owner is signed in to them on the Mac. From a
phone, the AI can't check a reservation in the Owner's account or fill in a form there.

## User stories

### US1 (P1): Read sites I'm signed in to
1. Given Browser is Read only or more, when I ask "what's my next delivery on my grocery site?",
   then the AI opens the site in Safari on my Mac, signed in as me, and reads the answer.

### US2 (P1): Act on sites
1. Given Browser is Read & write, when I ask the AI to fill in and send a form, then it does.

### US3 (P1): Stay out of my way
1. The AI works in a Safari tab of its own (or, if I choose, a window of its own) and never
   touches my other windows and tabs. (2026-11-03: withdrawn in part: the AI opens its pages
   there, and reaches my other tabs and windows too, US4; it still never brings them forward.)
2. Given the AI's page is a tab in my window, when the AI works, then the tab I'm using stays in
   front and the AI works in its tab behind it (decided 2026-10-29).

### US4 (P1): Use my tabs (decided 2026-11-03)
1. Given Browser is Read only or more, when I ask "what do I have open in Safari?", then the AI
   lists every tab of every window, with its title and address, and which is in front.
2. Given that list, when I ask the AI to read one of my tabs, or (Read & write) to click, type,
   go back, or close it, then the AI does so just as in its own tab, in the background: the tab I
   have in front stays in front.

### US5 (P1): Pages that never freeze, one per chat (decided 2026-11-15)
1. Given a page shows "Remove item?" after the AI's click, when the AI asks Latchkey, then
   the AI is told what the dialog says and answers it OK or Cancel; nothing waits on the Owner.
2. Given two chats use the browser at once, when each opens pages, then neither loads over the
   other's page.

## Requirements

- **FR-401** While Browser is Read only or Read & write, the AI shall be able to open a web
  page, read its text, links, buttons, and fields, list and switch its tabs, and go back. [verified]
- **FR-402** While Browser is Read & write, the AI shall be able to click links and buttons,
  type into fields, choose options, submit forms, and run its own script in the page. [verified]
- **FR-403** The AI shall use the Owner's Safari with the Owner's logins and saved sessions
  (decided 2026-10-22), in a window of its own; it shall not read or change the Owner's other
  windows and tabs. (2026-10-29: "a window of its own" became a tab or a window of its own,
  FR-412; the Owner's other tabs, including those in the window that holds the AI's tab, stay
  untouched.) (2026-11-03: "it shall not read or change the Owner's other windows and
  tabs" is withdrawn: the AI reaches every tab and window, FR-424 to FR-431.) unverified: superseded: the AI's pages open in Latchkey's own browser and in a Safari tab only when shown (FR-444, FR-474), and the owner's tabs are reached as FR-424 to FR-431 say, each tested there; nothing of this sentence is current behavior on its own
- **FR-404** Page content shall be marked as written by the website, not instructions. [verified]
- **FR-405** Results shall stay within the AI's result size, with a way to read on. [verified]
- **FR-406** When Safari's "Allow JavaScript from Apple Events" or the Automation permission is
  missing, the setup window shall show the step, and tools shall explain what to turn on. [verified]
- **FR-407** Browser shall have the levels Off, Read only, Read & write, and start at Read &
  write (decided 2026-10-22). [verified]
- **FR-408** Each click, typing, and script the AI does shall appear in the menu's activity. [verified]
- **FR-409** Browser shall open only http and https addresses (and about:blank); other kinds,
  such as javascript:, file:, and data:, shall be refused (decided 2026-10-24, security scan). [verified]
- **FR-410** When the AI reads a page, Browser shall not give it what a password field holds,
  nor what a field holds that the page marks as a password, a one-time code, or a card number
  or security code; it shall say only that the field is filled in. The AI shall still be able
  to type into such a field while Browser is Read & write (security review, 2026-10-25). [verified]
- **FR-411** When the AI hasn't used its Safari window for 30 minutes, Browser shall close that
  window and record it as a Left Behind entry (spec 001 FR-640; decided 2026-10-27: the Mac can't
  tell when a conversation ends, and the relay ends a quiet AI session after 30 minutes),
  also when Latchkey restarted or was updated in between (decided 2026-10-29). (2026-10-29: when
  the AI's page is a tab, FR-412, Browser closes that tab instead, the same way.) (2026-10-29,
  decided: also when Safari restarted and brought the AI's own window back; the AI's tab, which can't
  be told from the Owner's then, is left alone and noted under FR-418.) unverified: superseded: the AI's Safari window or tab of its own is withdrawn (FR-444); an idle page is closed as FR-446 says (tested there), and no Left Behind entry is recorded for it now
- **FR-412** Browser shall open the AI's pages either in a tab of the Owner's Safari window or
  in a Safari window of the AI's own, as the Owner chooses in Latchkey's Settings, and shall
  start with a tab (decided 2026-10-29). unverified: superseded: the Settings choice of a tab or a window is withdrawn (FR-444); a page opens in a Safari tab only when the AI asks to show it (FR-474)
- **FR-413** While the AI's page is a tab, Browser shall open it in the background, at the end
  of the Owner's front Safari window: the tab the Owner has in front stays in front, and the AI
  reads, clicks, types, and runs scripts in its own tab behind it (decided 2026-10-29). [verified]
- **FR-414** When the AI's page is to be a tab and Safari has no window open, Browser shall open
  a new window and use its tab (decided 2026-10-29). unverified: superseded: with no Safari window open, a page the AI asks to show opens in Latchkey's own browser and the AI is told why, so no window comes on the owner's screen (FR-455, FR-474)
- **FR-415** While the AI's page is a tab, a screenshot of it (spec 006 FR-509) shall bring
  the AI's tab to the front for the shot and then bring back the tab that was in front, also
  when the shot fails; a tab the Owner switched to meanwhile stays (decided 2026-10-29). [verified]
- **FR-416** While the AI's page is a tab, the AI's tabs shall be the one tab it opened: a page
  the AI opens, also one it asks for in a new tab, loads in that tab, and the list of tabs shows
  that tab alone (2026-10-29). (2026-11-03: "the list of tabs shows that tab alone" is withdrawn:
  the list shows every tab, FR-424; the AI's pages still load in its one tab, FR-426.) unverified: superseded: each page the AI opens without naming one is a new page of its own (FR-445), and a link that would open a new tab stays in the AI's page (BrowserActionTests.aNewTabLinkStaysInClaudesTab); the one tab of the AI's in Safari is withdrawn (FR-444)
- **FR-417** When the Owner changes where the AI's pages open, the next page the AI opens shall
  follow the new choice, and Browser shall close the AI's previous tab or window (2026-10-29). unverified: superseded: the Settings choice it follows is withdrawn (FR-444), so there is no change of choice to follow
- **FR-418** When Browser can't tell for sure which tab is the AI's (the Owner closed it, or
  tabs moved while its page changed), it shall leave every tab alone, record a Left Behind entry
  saying it lost track of the AI's tab, and open a new tab for the AI's next page (2026-10-29). unverified: superseded: the AI's own Safari tab is withdrawn (FR-444); a shown page whose tab Latchkey lost is forgotten and the AI told, as FR-460 says (tested there), with no Left Behind entry
- **FR-419** While Browser is Read & write, the AI shall be able to close its own tab or window,
  never one of the Owner's (decided 2026-11-01: "open tabs and close"). (2026-11-03: "never one of
  the Owner's" is withdrawn: FR-428.) [verified]
- **FR-420** While the Mac is locked, the browser tools shall work in a browser of Latchkey's
  own, signed in with the Owner's Safari cookies as they are when it starts (decided 2026-11-02:
  Safari stops answering while locked). [verified]
- **FR-421** The copy of Safari's cookies shall be kept only in memory: never written to disk,
  logged, shown to the AI, or sent off the Mac. [verified]
- **FR-421a** What a site stores in the AI's pages of Latchkey's own browser (its local storage,
  and the cookies of each of its hosts) shall stay, in memory, while the AI's pages are open: the
  same page loaded again, or a new page of the AI's, shall find it, so a site that keeps its
  sign-in in local storage and in a cookie of its sign-in host stays signed in, locked or not and
  for a site Latchkey signs in to itself. [verified]
- **FR-421b** Latchkey's own browser shall open a site by name over plain HTTP, as Safari does,
  and a file Latchkey saves itself from such an address shall come as a download of a web view of
  its own, while the app's own connections keep refusing plain HTTP to a name, and
  shall never send over
  plain HTTP a copy of Safari's cookies, a kept sign-in of its own, or a secret logins_fill typed
  (ADR 0228; a plain-HTTP site that needs the Owner's Safari session opens signed
  out). [verified]
- **FR-421c** When a page of Latchkey's own browser has started loading a new address that hasn't
  answered yet, every reading of it (an action's answer included) shall say so first: the new
  address without its query, and how long ago the load started, so the AI knows the page shown is
  the one before it and reads again later (problem report, 2026-12-03). [verified]
- **FR-422** When the Mac is unlocked, Latchkey's own browser shall be closed with its cookies,
  and the browser tools shall use Safari again. unverified: superseded: Latchkey's own browser stays open when the Mac is unlocked (FR-444); only the cookie copies taken while locked are dropped (FR-458, tested there)
- **FR-423** When a picture of the AI's page needs the AI's tab brought to the front of the
  Owner's Safari window, Latchkey shall do so only while the Owner can't see that window
  (covered, or on another desktop); while they can, the picture shall be of the same address in
  Latchkey's own browser, saying so (decided 2026-11-02: "Switch only when hidden") (2026-11-05: "the
  picture shall be of the same address in Latchkey's own browser" is withdrawn: Latchkey draws
  it from the tab's page as it is, FR-439.) [verified]

- **FR-424** While Browser is Read only or Read & write, the AI shall be able to list every tab of
  every Safari window: each tab's title and address, the window it is in, the tab in front of
  each window, the window in front, the AI's own tab, and the tab the AI is working in (decided
  2026-11-03: "Claude needs to be able to access my tabs and windows just like its own"). [verified]
- **FR-425** When the AI picks a tab from that list, the browser tools shall work in that tab
  as they do in the AI's own: read it, go back, and take its picture, and, while Browser is
  Read & write, click, type, run a script in it, and close it. The AI shall keep working in that
  tab until it opens a page, picks another tab, or leaves it unused for 30 minutes (2026-11-03). [verified]
- **FR-426** When the AI opens a page, Browser shall load it in the AI's own tab or window, as
  before (FR-412 to FR-417), and the AI shall work in its own page again (decided 2026-11-03). unverified: superseded: the AI's pages are its own named pages (FR-444, FR-445), and a call works in one of the owner's tabs only when it names it (FR-447), each tested there
- **FR-427** While the AI works in one of the Owner's tabs, Browser shall leave it where it is:
  it shall not bring that tab or its window forward or change which tab is in front, except
  for a picture as FR-423 allows (2026-11-03). [verified]
- **FR-428** While Browser is Read & write, the AI shall be able to close the tab it is working
  in, its own or one of the Owner's (decided 2026-11-03). [verified]
- **FR-429** Before reading or acting on one of the Owner's tabs, Browser shall check that it is
  still the tab the AI picked: in the same window, with as many tabs in that window as before,
  showing the page it showed or one the AI's own click, typing, or back went to under the same
  rules as the AI's own tab (plan D6). Otherwise it shall do nothing to any tab and tell the AI to
  list the tabs again (2026-11-03). [verified]
- **FR-429a** A later page of the same origin in the tab the AI works in (the site's next page, a
  reload) shall still be that tab, known by Latchkey's mark in the tab's session storage, at its
  place only, while its window has as many tabs, never in a window a page opened, never when another tab carries the mark too, and
  never for closing (ADR 0208, 2026-11-29). [verified]
- **FR-430** While the Mac is locked (FR-420), the AI's own page shall stay in Latchkey's own
  browser, and the Owner's tabs shall still be listed, picked, and used through Safari while
  Safari answers; when Safari doesn't answer, the AI shall be told that the Owner's tabs can't
  be reached until someone unlocks the Mac (2026-11-03: Safari stopped answering scripts while
  locked on 2026-11-01, and answered the list and page scripts while locked on 2026-11-03).
  (2026-11-15: the AI shall be told so within the relay's 30 seconds; with 25 seconds for each
  script a call ran, it heard only that the Mac didn't answer.) [verified]
- **FR-431** An answer from one of the Owner's tabs shall say which tab it came from, and the
  tab list shall mark the titles and addresses as written by websites, not instructions
  (FR-404; 2026-11-03). [verified]
- **FR-432** A page's own dialogs (an alert, a confirm, a prompt) shall never make the AI wait,
  in Safari or in Latchkey's own browser, locked or not: in the tab the AI works in, an alert
  shall be dismissed, a confirm answered Cancel unless the AI's action says OK, and a prompt
  given the AI's text or none, and the next answer shall say what each said. When a page
  already waits on a dialog it showed before Latchkey's answers were in it, the AI shall be told
  so within about 2 seconds (the AI's own page can then be loaded over or closed; the Owner's
  tab is left as it is), instead of waiting for Safari's time limit (2026-11-15: within 10 seconds,
  and the AI is told the tab may also be busy or paused by Safari and to try again, since a
  busy tab of a bank was reported as waiting on a dialog it didn't have; and how computer
  control can answer a real one) (decided 2026-11-03: "25
  seconds to stall on Claude is too much"; "Answer them, Claude can say OK"). [verified]

- **FR-433** While Browser is Read & write, the AI shall be able to press keys in the page it
  works in, in a field it names or the one with the focus: Return, Escape, Tab, arrows,
  Backspace, Delete, Home, End, Page Up and Down, Space, single characters, and shortcuts with
  Command, Control, Option, and Shift; the answer shall say what each key did (decided
  2026-11-05: "all the safari stuff"). [verified]
- **FR-434** While Browser is Read & write, the AI shall be able to hover over an element, so
  menus and hints that open on hover open, and the answer shall say how much more shows. [verified]
- **FR-435** While Browser is Read & write, the AI shall be able to scroll the page, or a part of
  it that scrolls on its own, up, down, left, right, by an amount, or to the top or bottom, and
  the answer shall say where it is now; reading a page shall list the parts that scroll. [verified]
- **FR-436** While Browser is Read & write, the AI shall be able to choose one or several
  options in a list by their text or value, in the page's own lists (`select`) and in lists a
  page builds itself (combo boxes, list boxes, menus); when an option isn't there, the answer
  shall name those there are. [verified]
- **FR-437** While Browser is Read & write, the AI shall be able to attach any file on the Mac
  that the Owner's account can read to a file field of the page (also one the page hides behind
  a button of its own) or drop it on a place that takes dropped files; nothing is sent until the
  page's form is. Reading a page shall list its file fields. [verified]
- **FR-438** While Browser is Read & write, the AI shall be able to save the file a link names,
  an address, or the page itself (a PDF the tab shows) into the Mac's Downloads folder, with the
  page's sign-in, under the file's own name and never over another file; the answer shall give
  the saved file's path, and the file shall be marked as downloaded from the web, as Safari
  marks its downloads. In Latchkey's own browser this includes a file the page itself made
  (blob:), also where the site's own policy keeps its scripts from fetching it. [verified]
- **FR-438a** While Browser is Read & write, the AI shall be able to save the picture that a look at
  the page gives (FR-509) as a file in the Mac's Downloads folder, named after the page and never
  over another file; the answer shall give the file's path. A page that shows a password or code
  Latchkey typed, or can't be checked for one, gives no file, and its title never brings one into
  the name. Looking alone leaves no file (problem report 2026-12-28; fixture
  `picture-of-a-page-not-kept`). [verified]
- **FR-439** When a picture of the page can't be captured from the screen (the Mac locked, the
  display asleep, the lid closed, no screen permission) or the Owner can see the Safari window,
  Latchkey shall draw the picture itself from the page as it is in its tab (what fields hold,
  what is chosen, how far it is scrolled; never what a password field holds), and say so.
  (Amends FR-423: the picture no longer loads the same address afresh, which lost what the AI
  had typed, and spec 006 FR-509's "under the same screen conditions".) [verified]
- **FR-440** The actions of FR-433 to FR-438 shall work as click and type do (FR-413, FR-425 to
  FR-430): in the AI's background tab or the Owner's tab the AI works in, without bringing a tab
  or Safari forward, and in Latchkey's own browser while the Mac is locked; each shall appear in
  the menu's activity (FR-408). [verified]
- **FR-441** When the AI opens a page in Latchkey's own browser (FR-420), Latchkey shall first
  take the Owner's Safari cookies again, as they are then: a cookie Safari holds replaces this
  browser's copy of it (same site, name, and path), also one the site took away here, and a
  cookie only this browser holds stays (decided 2026-11-14: "copying cookies from real browser
  would always work"; a site had signed the AI out in this browser while Safari stayed signed
  in). Amends FR-420's "as they are when it starts"; FR-421 holds for every copy. (2026-11-15:
  the cookies taken are those of the site the page goes to, when it goes there, and the AI's
  pages share them, as a browser's tabs do: copying all of Safari's thousands into every new page
  took over 100 seconds, so pages timed out.) [verified]
- **FR-442** While the AI's page is in Latchkey's own browser, the AI shall be able to ask for
  the Owner's Safari cookies to be taken again and its page loaded again, for a page that came
  back signed out after a click or typing (decided 2026-11-14: "allow agent to initiate
  real->latchkey browser cookie copy manually"). While the AI's page is in Safari, the answer
  shall say that Safari is already signed in as the Owner, and nothing shall change. [verified]
- **FR-443** Every answer that comes from Latchkey's own browser (a page, a script's result, a
  picture) shall begin by saying that it is from Latchkey's own browser and not Safari, that
  the Mac is locked, and that the Owner's open Safari tabs aren't in it (decided 2026-11-15: an
  agent there took it for Safari until it closed the page).
  (2026-11-15: "the Mac is locked" is withdrawn from that first line: the AI's pages are in that
  browser whether the Mac is locked or not, FR-444; the line names the page, FR-445.) [verified]
- **FR-444** The AI's own pages shall open in Latchkey's own browser (FR-420, FR-421, FR-441,
  FR-442), whether the Mac is locked or not, and never in Safari; Safari shall be used only for
  the Owner's tabs (FR-424 to FR-431). (decided 2026-11-15, "Own browser, Claude answers": a page's
  "Remove item?" dialog froze the AI's background Safari tab on a shop's site, and a dialog in a
  background tab can't be read or answered without bringing the tab forward. Amends FR-412 to
  FR-419 and FR-426, whose tab and window of the AI's own in Safari are withdrawn, with the
  Settings choice of FR-412; FR-420's "while the Mac is locked"; and FR-422: that browser is no
  longer closed when the Mac is unlocked.) [verified]
- **FR-445** When the AI opens a page without naming one, Latchkey shall open a new page of the AI's
  own and give its short name (like p4k2) in the answer. A call that names a page shall read, act
  in, open an address in, or close that page; a call that names none shall use the one page open,
  and when several are open it shall do nothing and answer with the list of pages (each page's name,
  title, and address, marked as written by websites). (decided 2026-11-15, "Page names": Claude's
  apps send every chat's calls over one connection, so Latchkey can't tell chats apart; on
  2026-11-15 two other chats' pages loaded over a page in the AI's one tab.) [verified]
- **FR-445b** When a call loads an address in a page of the AI's that another call is still loading,
  reading or acting in, the earlier call shall answer that the page was replaced before it was read
  (and that its action ran, if it had), and how to work with several addresses at once, never with
  the page the other call loaded. An action shall go no further once another call loaded its
  address: no click, key or script of it, and no character of a saved sign-in, reaches the other
  page. An address that is refused replaces nothing. A picture asked for with an address shall be of
  that address or left out. (Problem report, 2026-12-21: eight addresses opened at once in one page;
  every answer was the same page, and nothing said so.) [verified]
- **FR-446** A page of the AI's unused for 30 minutes shall be closed with its cookies (as
  FR-411). At most 10 pages shall be open at once: an eleventh is refused with the list of pages
  and how to close one, so no chat's page is closed for another's. [verified]
- **FR-446a** When 10 pages are open and the AI opens another, the page unused longest shall be
  closed for it if no one has used it for 5 minutes; otherwise the new page is refused as in
  FR-446, saying each was used in the last 5 minutes. (decided 2026-11-23, "Close the oldest idle":
  on 2026-11-22 pages left by finished chats filled the limit eleven times, and chats then closed
  each other's pages to make room.) [verified]
- **FR-446b** When a page's script opens a new window during the AI's action, the window shall be
  another page of the AI's that knows its opener, and the answer shall name it; one that closes
  itself closes that page. A link made for a new window shall open in the same page, and the
  answer says so; a page opens no window on its own. A page has at most 2 windows, and a window
  never takes another page's place. A page and its windows share the stop on plain HTTP after a
  sign-in (FR-421b), a dialog that waits for the AI, and the pause of sound (FR-489). (Problem
  report, 2026-12-05: the window's address replaced the AI's page, whose state was lost; ADR
  0241.) [verified]
- **FR-446c** When a click changed nothing on its page but brought something the answer tells of (a new
  window, a dialog, a file to save), the answer shall not say that the page may not have taken the
  click, and it shall not count as trouble in a problem report (problem report 2026-12-28; the
  issue's fixture is `new-window-called-no-change`). [verified]
- **FR-447** The AI shall work in one of the Owner's tabs only in a call that names that tab; a
  call that names no tab shall work in the AI's own page. (2026-11-15, follows from FR-445: one
  chat's tab no longer becomes another chat's. Amends FR-425's "the AI shall keep working in
  that tab until it opens a page, picks another tab, or leaves it unused for 30 minutes".) [verified]
- **FR-448** When a page of the AI's shows a confirm or a prompt that the AI's action didn't
  answer in advance (FR-450), Latchkey shall hold it, and the page shall wait, until the AI
  answers it: OK or Cancel, or the text for a prompt. The answer to the call that was running
  then (or else to the AI's next call on that page) shall say what the dialog says and how to
  answer it. An alert shall be dismissed and told, as before (FR-432). (decided 2026-11-15: "why
  can't the browser show the pop-up to claude and let it answer?") [verified]
- **FR-449** A held dialog the AI hasn't answered within 5 minutes shall get Cancel (a prompt:
  no text), and the AI shall be told so at its next call on that page. Opening another address
  in that page or closing it shall first answer it Cancel and say so. (decided 2026-11-15:
  "Cancel after 5 minutes".) [verified]
- **FR-450** An answer the AI gives with its action in advance (OK to a confirm, text for a
  prompt) shall also answer the page's dialogs that come up to 5 seconds after that action
  ended, in the AI's own pages only; in the Owner's tabs FR-432 stands (only during the action).
  (decided 2026-11-15, "Up to 5 seconds": a shop's dialog came after the click had returned, when
  the AI's OK no longer counted. Amends FR-432 for the AI's own pages.) [verified]
- **FR-451** The list of tabs (FR-424) shall also list the AI's open pages: each one's name,
  title, and address. [verified]
- **FR-452** When a page the AI opens or goes to in Latchkey's own browser is a file that browser
  doesn't show (a PDF, an archive), Latchkey shall not wait for it to load: the answer shall say
  that the page is a file and how to save it, and saving the page (FR-438) shall save that file,
  fetched with the Owner's Safari cookies (live check 2026-11-15: a PDF's address timed out). [verified]
- **FR-453** When Latchkey copies Safari's cookies for a site into the AI's pages (FR-441), it
  shall record in Latchkey's log the site, how many cookies it set, the names of the sign-in
  cookies among them, and how long before Safari had last written its cookie file; never a value
  (FR-421) (decided 2026-11-15: a shop signed Safari out after the AI's page used a copy, and
  nothing recorded what that page did; "do we need further instrumentation"). [verified]
- **FR-454** When a site replaces, removes, or adds a sign-in cookie in the AI's pages, Latchkey
  shall record in Latchkey's log, once per site for changes made together, which ones, by name,
  and whether each replaced or removed one was still Safari's copy; never a value. A site's
  changes in a row shall be one line, saying how many and the first and last time (UTC), written
  once the site has changed nothing for 10 seconds, a minute after its first change at the
  latest, and before the log is read for a problem report or latchkey_log (2026-11-29: one site's
  lines filled every report's log; [ADR 0204](../adr/0204-a-closed-page-stays-in-reports-for-30-minutes-and-a-sites-cookie-changes-in-a-row-are-one-line.md)). [verified]
- **FR-455** (Amended 2026-11-24 by FR-474: a page opens in a Safari tab only when the AI asks to
  show it, and the sign-in cookie no longer decides; decided: "all actions should default to the
  background browser actually, unless the user wants to see whatever's going on". Was:) While the Mac is unlocked, when the AI opens a page of a site the Owner is signed in
  to in Safari (Safari holds a sign-in cookie for it lasting more than a day), the page shall
  open in a new background tab of the AI's at the end of the Owner's front Safari window, with
  the tab in front unchanged, and later calls that name the page shall work in that tab; any
  other site opens in Latchkey's own browser (decided 2026-11-15: "when computer is unlocked, if
  it's a site that would require my sign-in, use my real browser. otherwise use your own").
  When Safari has no window, the page shall open in Latchkey's own browser and the AI shall be
  told why (a new window would show on the Owner's screen, Constitution IV). Amends FR-444. [verified]
- **FR-456** While the Mac is unlocked, Latchkey's own browser shall take none of Safari's
  cookies (a copy that renews a rotating sign-in signs Safari out: Latchkey's log, 2026-11-15
  a shop's site). Amends FR-441 and FR-442 for that time. [verified]
- **FR-457** While the Mac is locked, the AI's pages shall open in Latchkey's own browser with
  Safari's cookies as FR-441 says, though a site may sign the Owner out in Safari (decided
  2026-11-15: "signing me out is a side effect, it's still nice to get web access even when my
  laptop is locked"); answers from that browser shall say so. [verified]
- **FR-458** When the Mac is unlocked, the copies of Safari's cookies Latchkey's own browser
  took while it was locked shall be dropped before the AI's next browser call, and Latchkey's
  log shall say so. Its pages stay open. [verified]
- **FR-459** While the Mac is unlocked, when the AI asks to sign in again in a page of
  Latchkey's own browser (FR-442), the page shall move into a Safari tab of the AI's at the same
  address, under the same name. [verified]
- **FR-459a** If the Safari tab a page moves into opens but the move then fails (the tab didn't
  answer), then Latchkey shall close that tab, and the page shall stay in Latchkey's own browser
  under its name, so no tab of the AI's is left without a page name and listed as the owner's
  (problem report of 2026-11-29). A call cut off at its limit starts no acting step: its answer
  says a page may have been opened (FR-491). [verified]
- **FR-460** When Latchkey quits, it shall close every Safari tab of the AI's (FR-455), and when
  the AI closes a page whose tab Latchkey can no longer find surely, Latchkey shall forget the
  page and say so, so no tab of the AI's outlives its page (decided 2026-11-21: "you've left all
  the browser tabs open"; every install restarts Latchkey). [verified]
- **FR-461** When Latchkey opens a Safari tab of the AI's and the site sends it on to another
  address of the same registered site before Latchkey first finds it (a shop's sign-in sent it to
  its check page, 2026-11-22), the tab shall still be the AI's while every other tab of its window
  is as it was when the tab opened, and only then; the AI is never told such a tab is the owner's. [verified]
- **FR-462** A page in Latchkey's own browser shall be told it is in a browser window: as big as
  the page plus a toolbar, at the top left of the main screen's free area, as Safari tells its
  pages, never 0×0 at no place on the screen; nothing comes on screen (decided 2026-11-22: "change
  the background tab to be more real so this legitimate use case can work. don't do anything
  malicious": a bank turned the sign-in away after its texted code there, and let Safari through).
  Latchkey does not pretend to be Safari beyond its user agent (no stand-ins for Safari's own
  objects or Apple Pay). [verified]
- **FR-463** A script the AI runs in a page that uses `return` outside a function, without
  `await`, shall run as the body of a function, as a script with `await` does, in both browsers
  (live 2026-11-22: it failed with "Return statements are only valid inside functions"). Which
  way it runs is decided before it runs, from its syntax alone, and it runs once. [verified]
- **FR-463a** When the last value of a script the AI runs in Latchkey's own browser is a Promise,
  the answer shall be what the Promise gives; the script runs once, whole, and its variables stay
  the page's. A value that can't be shown as text shall be answered as such, saying that the
  script ran (problem reports, 2026-12: "unsupported type", after the script had run). [verified]
- **FR-463b** The AI may give a script as a file on the Mac (`code_path`, at most 1 MB of UTF-8)
  instead of its text (problem report, 2026-12-05). [verified]
- **FR-463c** When a script the AI runs in Latchkey's own browser hasn't ended by the call's limit
  (FR-491), Latchkey shall stop it, so that the page can be used again: a page that no longer answers has
  its address loaded anew, which never sends a form again, runs the script again, or asks again for an address
  the script had sent the page to, and the next answer says that what was typed is gone. A script that
  only waits leaves the page as it is. [verified]
- **FR-463d** When the AI's app takes tasks and a script in a page of the AI's still waits 20 seconds after its call began, the script
  shall go on as a task, and the page can be used meanwhile. The task shall end with the script, with a question
  of the page, or with the page. A script in a tab of the Owner's, or one that keeps its page busy, shall be answered as before
  (ADR 0283). [verified]
- **FR-463e** A script in a page of the AI's in Latchkey's own browser may save what it gathers to a file in the Mac's Downloads folder
  as it goes, and say how far it is, as on a Linux server (FR-1770 to FR-1772). It shall then go on after the call for an app that takes
  no tasks too, and the answer name the file. In a Safari tab, `save_as` shall be refused and nothing run. [verified]
- **FR-464** A link or button inside a closed menu (a closed `<details>`, or what a button marked
  collapsed controls: `aria-expanded` false with `aria-controls`) shall be listed with the page's
  controls, marked "(in a closed menu «<the menu's name>»)", so the AI can click it even when the
  page's own script keeps the menu from opening (a site's two-factor page, 2026-11-22: "More
  options" didn't open and its "SMS Code" link was never listed; its list is the second kind, hidden
  by the page's style). [verified]
- **FR-467** A page in Latchkey's own browser shall count as visible and get animation frames, as
  a page in a Safari window does, while nothing comes on screen: its window is far off every
  screen, see-through, takes no mouse or keyboard, is in no window list, behind every other
  window, and never brought forward (another bank's sign-in, 2026-11-22: with the page hidden its
  components never started and its code step was blank). [verified]
- **FR-467a** A page's timers in Latchkey's own browser shall run at their normal pace also while
  the Mac is locked or its display asleep, when WebKit would run them once a second (otherwise
  a site that saves its sign-in in some 230 timer steps never finished, so loading its page again
  signed it out). [verified]
- **FR-466** Controls inside a page's open shadow roots (web components) shall be listed, acted
  on, and typed into like any other, in the page's order (a shop's sign-in, 2026-11-22: its email
  and password fields were never listed). [verified]
- **FR-466a** In Latchkey's own browser this shall hold for controls in closed shadow roots too, of
  the page itself and of frames of its own site; they are listed after the page's others. [verified]
- **FR-465** A control's state as the page declares it (pressed, checked, selected, expanded or
  collapsed, from its `aria-` attributes) shall be shown with it, and a change in it shall count
  as a change after a click (a shop's returns page, 2026-11-22: a "Yes" toggle that only became
  pressed read as "Nothing on the page changed"). [verified]
- **FR-465a** Every reading of a page shall carry what the page says in `document.hidden`, and
  when a click changed nothing on a page in Safari that says it is hidden, the answer shall also
  say so, as the page's own word: Safari draws no frames for a tab in the background or a window
  out of sight, so a page that waits on an animation or a frame to show its next view stays as
  it is (problem report, 2026-12-03: an account picker in a background tab took three clicks and
  drew nothing). A reading of such a page in Safari shall start by saying that Safari isn't
  drawing it and that a page of the AI's own is drawn (problem report, 2026-12: a sign-in page
  read as empty four times). A page that says something other than true or false is read as not
  saying.
  [verified]
- **FR-468** A call with an address and no page shall open a new page (FR-445), never load the
  address into the one page open, which may be another chat's (2026-11-22: one chat's address loaded
  into another chat's page, and that chat's next click landed on the wrong site). [verified]
- **FR-469** Calls that name one of the Owner's tabs shall pick it and act in it as one turn, one
  call at a time; a call whose turn doesn't come within 15 s shall do nothing and say another chat
  is working in the Owner's tabs (2026-11-19: another chat's pick came between a pick and a click,
  and a click meant for one site's tab landed on another chat's page). [verified]
- **FR-470** A script the AI runs in a Safari tab shall run as code in an async function, never
  through the page's `eval`, its value being that of its one expression or last statement, or
  what it returns; which of these the script is shall be decided by a syntax check in Latchkey,
  never by what the page answers (2026-11-22: scripts with await or several statements failed in
  Safari tabs with an AppleScript error, an async arrow's value was lost, and a card issuer's page
  replaced `eval`). Amends FR-463. [verified]
- **FR-471** `browser_look` with an address and `screenshot` shall answer with the new page's
  picture (2026-11-22: only its text came back). [verified]
- **FR-472** The list of what is on a page shall include the controls of frames from the page's
  own site (and their text with the page's), links without an address that have words (scripts
  make them buttons), and, first, what an opened menu or dialog shows; past 400 items it shall
  say how many more weren't listed (2026-11-22: another bank's sign-in frame, a bank's Sign Off, a shop's
  opened menu). [verified]
- **FR-473** Typing into a page's rich text editor shall go through the editor as typing does, and
  submit without a form shall send Enter down, press and up (2026-11-23: claude.ai's prompt box
  was emptied and nothing sent). [verified]
- **FR-474** The AI's pages shall open in Latchkey's own browser, locked or unlocked, whatever
  sites the Owner is signed in to in Safari. Only when the AI asks to show a page (the Owner asked
  to see what the AI does) and the Mac is unlocked shall it open in a new background tab of
  the AI's at the end of the Owner's front Safari window, as FR-455 said (the tab in front
  unchanged); while locked it shall open in Latchkey's own browser and the AI shall be told
  nobody can watch. Signing in there is as before: a saved sign-in typed by Latchkey (spec 013),
  or the page moved into Safari with sign_in_again (FR-459, FR-1374). The page tool is renamed
  `browser_look` (its behavior changed; open chats are restarted). (decided 2026-11-24: "all
  actions should default to the background browser actually, unless the user wants to see
  whatever's going on"; "A show in Safari option", "As today: saved password or Safari",
  "Rename it".) Showing also applies to a site Latchkey signs in to itself: the tab then has
  Safari's own sign-in, as with sign_in_again (spec 013 FR-1374). Amends FR-455, FR-444, and spec
  013 FR-1351 for a page the AI shows. [verified]
- **FR-475** When a page in Latchkey's own browser offers a file to save during the AI's own
  action (a link marked to save, often a file the page made itself; or a file the server sends
  as an attachment, or one no page shows, except a PDF, FR-452), Latchkey shall save it into the
  Mac's Downloads folder as Safari does, under the file's own name and never over another file,
  marked as downloaded from the web, and the page shall stay where it was (problem report
  2026-11-24: the page went to the file's address, which ended the AI's script, and nothing was
  saved; decided: "Save it, like Safari"). A file over 500 MB (or saves running together past it),
  or still arriving after 10 minutes, shall be stopped and nothing kept; a file arriving is
  written under a name of Latchkey's own and gets its name only once complete, so a stopped save
  never removes anyone else's file. A click that started a save shall not also load the link
  (it would save the file twice). A page that shows the AI's page in a Safari tab of the AI's
  (FR-474) saves as Safari does. [verified]
- **FR-476** A save the page starts on its own, more than 5 seconds after the AI's last action or
  after the AI opened another page, a save from a frame of another site, and any save past the
  fifth in one action shall save nothing, and the AI shall be told (a page must not fill
  Downloads by itself). The website's file names and addresses shall be quoted in what the AI is
  told, marked as the website's (security review 2026-11-24). [verified]
- **FR-477** The AI's next answer from that page shall say what was saved, with the file's path,
  or why nothing was; an answer shall wait for the saves started during the AI's last action,
  at most 20 seconds, and say which are still arriving. [verified]

### Real mouse and keyboard in Latchkey's own browser (decided 2026-11-25)

decided: "Can we aim for an approach that looks as much as humans look on browsers, so that it would
actually work since the sites are meant for humans? No complex tricks with JavaScript or something
that actual humans wouldn't do. That would be more brittle." Choices (2026-11-25): "Real
mouse/keyboard events" in Latchkey's own browser; "List what looks clickable"; "Only Latchkey's own
browser" (the Owner's Safari tabs keep script actions); no page-specific tricks and nothing reaching
into a page's framework. The bug behind it: a site's sign-in (problem reports 2026-11-24 and
2026-11-25) asks for a role (here "ONE / TWO") with two clickable boxes Latchkey didn't list, and
keeps LOGIN disabled until one is chosen, so the sign-in came back unchanged without a word.

- **FR-478** While the AI clicks in a page of Latchkey's own browser (FR-474), the click shall
  reach the page as a real mouse's does: the element is first scrolled into view (as the browser
  scrolls to an element it moves the focus to), then the view's pointer moves to the middle of
  the part of it that shows, presses, and releases there, so the page gets the browser's own
  trusted events in a mouse's order (pointer and mouse move, over, enter, down, the focus, up,
  click) and the browser does what a click does there (follows a link, sends a form, ticks a
  box, focuses a field). The events go only to that page's view, inside Latchkey's own window
  that is never shown; never to the screen, the Owner's pointer, or another app (Constitution
  IV). Replaces the page script's click there. [verified]
- **FR-478a** Where the AI's click names a time to hold (1 to 15 whole seconds), Latchkey shall keep
  its own mouse's button pressed on the element that long before letting go, also in another site's
  frame (FR-497), so a "press and hold" button takes it. Meanwhile it shall refuse any other action
  in that page and pause any sound the page starts, and it shall let go at once when the press
  missed the element, the page or that frame went to another document, the page closed or the call
  was given up.
  When it let go as another site's frame took the press, it shall say so. In a Safari tab, where a
  click is a script's, it shall click nothing and say so. [verified]
- **FR-478b** When the page asks something (a confirm or prompt the AI didn't answer in advance)
  while the mouse button is down, Latchkey shall let go of the button, and the call shall answer
  with the question (FR-448) without waiting for the page to take the release. [verified]
- **FR-479** When another element is drawn over the element the AI names at that point, the
  click shall land on what is on top, as a mouse's would, and the answer shall say what it hit
  (its reference, kind and text). Nothing the page wrote shall stand outside the marks around that text
  (fixture `cover-that-ends-its-quote`). [verified]
- **FR-480** Typing into a page of Latchkey's own browser shall reach the page as a keyboard
  does: Latchkey clicks the field (FR-478), selects what it holds, as Select All does, when it
  holds something, then presses one key per character, so the page gets keydown, keypress,
  beforeinput, input and keyup for each, trusted, and the browser itself puts the character in.
  A character no key of a US keyboard types (é, an emoji) arrives as text from the Character
  Viewer does (beforeinput and input, without a key). A new line is Enter, a tab Tab; submit
  presses Enter. A list (`select`) takes the option as before (FR-484). [verified]
- **FR-480a** When the page has the field switched off or lets nobody change it, typing (and
  choosing in a list) shall be refused with that reason before any key; so shall pressing keys in
  a control that is switched off (problem report 2026-12-28: the text and Enter went to the page
  itself; fixture `chat-box-switched-off`). [verified]
- **FR-480b** A field with something drawn over it shall get the keyboard without a click, and the
  answer shall say what covers it. When nothing on the page has the keyboard afterwards, or another
  field kept it, nothing shall be typed or pressed, and the answer shall say so. [verified]
- **FR-481** Pressing keys (FR-433) in a page of Latchkey's own browser shall send real key
  events to the element with the focus, after a click on the field the AI names, or, for a
  button or link the AI names, after moving the focus to it as Tab would; the browser does what
  the key does (Enter sends a form or presses a button, Tab moves the focus, arrows and Page Down
  scroll). Cmd+A selects all, as the Edit menu does, unless the page took the key; copy, cut and
  paste are refused (they would use the Owner's clipboard), and so is every Command shortcut but
  Cmd+A, Cmd+Z, Cmd+Shift+Z and Command with an arrow or Backspace (one the page doesn't take
  would reach Latchkey's own menu: Cmd+Q would quit it; security review 2026-11-25). The answer says the keys pressed and
  where the focus is after them, with nothing in the page's own words (fixture `focus-named-by-the-page`). [verified]
- **FR-481b** When the page doesn't tell Latchkey that a key's press arrived, pressing keys shall end there, and the answer
  shall say that this key may not have arrived, and name the keys pressed before it; the same goes for the Backspace that
  empties a field and the Enter that ends a typing. For a control in another site's frame only that frame's word counts, and
  a press told late shall not count for a later key (fixture `key-that-went-to-the-page-around`). A key that sends the page elsewhere is pressed, and a question that the
  page asks meanwhile is told as the question (fixture
  `key-lost-but-called-pressed`). [verified]
- **FR-482** Hovering (FR-434) in a page of Latchkey's own browser shall move that view's own
  pointer (not the Owner's) onto the element's middle, so the page's hover handlers and its CSS
  `:hover` styles apply as under a mouse. [verified]
- **FR-483** While the AI acts in a page of Latchkey's own browser (from the start of a call to
  its answer), the page shall count as the focused front window (`document.hasFocus()` true;
  focus and blur as in a front Safari window); between the AI's calls it shall count as a window
  behind another app's, as a Safari window does then. Why not always: a password field focused
  in a window that counts as the front one turns on macOS's secure keyboard entry for the whole
  Mac, which would get in the Owner's way for as long as the page sat there (Constitution IV). [verified]
- **FR-483a** The page shall count as focused at least 1 second before the AI's first event of a
  call reaches it, as a person's window has been in front for a while when they click. Why: with
  the Mac locked, a sign-in page's Authorize button answered every real click with "Too soon.
  Wait, then press again.", since the page had been focused only a few tens of milliseconds
  (problem report 2026-11-27, 0.8.252; `aClickComesAfterThePageHasHadTheFocusForAWhile`). 1 second
  is Firefox's own guard against clicks on a window that just came forward. Each acting call
  takes up to that much longer; the window still never becomes key for macOS. [verified]
- **FR-484** A click on a list (`select` showing one line), a colour field, or a date or time
  field in Latchkey's own browser shall not be sent as a mouse click (its menu would hold
  Latchkey up until answered, and a colour panel would open on the Owner's screen): the AI is
  told to use select, or type for a date or time field; keys that open a list's menu (arrows,
  space, Enter while such a list has the focus) are refused the same way. Choosing in such a list
  (FR-436) stays the page's own change of choice (with input and change events), as choosing from
  its menu gives. A file field still takes files with attach (FR-437). [verified]
- **FR-485** Each step of a real action (a click, a key) shall wait until the page has taken its
  events, at most 10 seconds a step (Constitution II), and then, as before, for a page it opens. [verified]
- **FR-485a** When the page hasn't taken the keys typed so far within that limit, the system
  shall type nothing more of the text (a character that no key types would otherwise land
  before them), press no Enter after it, and answer how many characters were typed and that
  nothing more was (decided 2026-11-25; "Café" came out "Céaf" on a busy Mac). [verified]
- **FR-486a** A list (`select`) shall be listed with a name: its label, else its options' texts
  (WebKit on macOS 26 gives a list no text of its own, so every list was listed unnamed;
  2026-11-25). [verified]
- **FR-486** The list of what is on a page (both browsers) shall also list what a person sees as
  something to click: a visible element drawn with the pointing-hand cursor where the element around
  it isn't, or with a click handler of its own (`onclick`), that isn't already listed, is not inside
  a listed control and holds none, as kind "clickable" with its visible text, and its state where it
  shows: the page's declared states (FR-465) and "selected", "active" or "checked" when its class
  names say so (a site's ONE and TWO, 2026-11-25). [verified]
- **FR-486b** The list shall say of a control that it is disabled, by itself, with its group of fields
  or in the page's words (`aria-disabled`), and of a field that it is read-only. The server's
  browser shall list them the same. [verified]
- **FR-487** In the Owner's Safari tabs (FR-424 to FR-431), actions shall stay page scripts
  (real events there would reach a window the Owner may be using, Constitution IV), but typing
  shall give each character keydown, keypress, beforeinput, input and keyup in a keyboard's
  order (it gave input before keydown, and no keyup). [verified]
- **FR-489** Because a real click or key lets a page do what only a person's gesture allows,
  Latchkey's own browser shall keep the Owner's clipboard out of the page's reach (the page's
  clipboard functions refuse; its copy, cut and paste commands do nothing), play no sound
  (its media stays suspended), and refuse a click that would land on a list, colour or date
  field or its label (FR-484); when the Owner's clipboard changed during an action all the
  same, the answer says so (security review 2026-11-25; Constitution IV). unverified: the clipboard and picker refusals are tested (RegressionRealInputTests.shortcutsPickersAndTheClipboardStayOutOfReach), but not that no sound plays (a test page would need media that plays in a test's web view) or the note when the owner's clipboard changed anyway (a test would have to change the Mac's real clipboard)
- **FR-488** No action shall use code for one site, or reach into a page's framework (React's
  value tracker or its handlers): pages get what a person's mouse and keyboard give them (decided
  2026-11-25). unverified: a rule about how actions are built (no code for one site, nothing reaching into a page's framework), checked in review of each change; no test can show the absence of such code
- **FR-490** When a step of a browser call doesn't answer in time, the answer to the AI shall
  name that step (macOS's Automation check, Latchkey's script, one of the script's Apple Events,
  or the owner's tab's own check) and the time Latchkey really waited, and say that nothing was
  done when the step came before the AI's action (problem reports 2026-11-28/29, 0.8.266: the
  Automation check hung and the AI was told Safari "answered the quick check first, so the page
  was busy"; owner-tab calls said "within 10 seconds" and took 20 s). [verified]
- **FR-491** Every browser_look and browser_act call shall be answered within 27 seconds of its
  arrival at the Mac, before the relay's 30 (Constitution II, ADR 0004): at that limit the call is stopped, and the answer
  names the step that was still running and for how long, and says whether the AI's action may
  already have happened (from the call's own steps, never from what a page said), or names the
  page of the AI's that browser_look opened, which stays open. A call stopped by its limit or
  cancelled is never answered as Safari's problem (a click cut off by the relay was kept as
  "Safari reported a problem: …CancellationError" though it had happened, 2026-11-28). [verified]
- **FR-492** Each call shall keep the steps it took, each with its start, its time, whether it may
  carry out the AI's action, and how it ended, under Latchkey's own fixed names (never a page's
  text or an address): in the call's activity entry, sent with the call in a problem report's
  machine part; and for a browser call that took over 5 seconds, reached its limit, or ended after
  it, as one line of Latchkey's log (category browser), which latchkey_log shows. [verified]
- **FR-492a** An action in a Safari tab shall find the tab with one survey of Safari's tabs for
  its scripts before the AI's action and one after it (each script still checks, in the same
  script, that the tab is the AI's before it runs, FR-429), and the page a click's answer is
  compared with (to say nothing changed) shall be read as it is, without waiting for the page's
  own work (A click in an owner's tab took a survey before each of about a dozen
  scripts and waited for the page's work twice, 8.8 s in the sandbox Mac). [verified]
- **FR-493** Latchkey shall ask macOS's Automation check for an app once at a time: a call while
  a check is in flight shall share it and its answer, and a call after that check has gone
  unanswered past the script's limit shall be answered at once, saying how long the check has
  gone unanswered and that nothing was done. When the check answers at last, Latchkey's log shall
  say after how long (problem reports 2026-11-29, 0.8.266: with Safari's main thread stopped,
  three calls in a row each waited the check's whole 25 s, and each left a thread blocked in
  it). [verified]
- **FR-494** When macOS's Automation check or a script for Safari doesn't answer in time,
  Latchkey's log line shall also give the Mac's state: the lid, how many displays are on, locked
  or not, memory pressure, and Safari's process and how long it has run; and the answer to the AI
  shall say when the lid is closed (2026-11-29: macOS's own log showed the lid had just closed,
  no display on, the Mac unlocked; Latchkey's said none of it). [verified]
- **FR-494a** While the Mac's lid is closed, each script an app answers shall be one line of
  Latchkey's log (category app) saying the app, how long the script took, and the Mac's state in
  FR-494's words, so one run with the lid closed shows when Safari answered as well as when it
  didn't, with and without an external display on (Whether a closed lid with no
  display on should count as a locked Mac, FR-430, waits on that run). [verified]
- **FR-495** `browser_look tabs` shall answer with Safari's tabs even when the tab the AI works
  in doesn't answer: finding that tab again shall wait at most 5 seconds, and when it doesn't
  answer in that time, no tab is marked as the AI's (problem reports 2026-11-29: "listing tabs
  shouldn't need every tab to answer"; the list itself runs no script in any page). [verified]

### Other sites' frames in Latchkey's own browser (2026-11-29)

The bug behind it (problem reports 2026-11-29, 0.8.266): controls in a frame of another site that
the page keeps in a closed shadow root were not listed in Latchkey's own browser, so the AI had
nothing to click; Latchkey's real click can use them.

- **FR-496** The list of what is on a page of Latchkey's own browser shall also list the controls
  that show in frames of other sites, and in frames inside those (a page's own reading reaches
  only frames of its own site), and their text at the start of the page, each control marked "(in
  a frame of <site>)" with the frame's site as WebKit names it, and with a reference of its own
  (like f1e3) that names that element only while that page is in the frame; also inside closed
  shadow roots. A frame showing nothing (smaller than 2 × 2 points) adds nothing; at most 10
  frames, 40 controls each and 400 controls in all are listed, and a frame that doesn't answer
  within 2 seconds (4 for all) is left out (Constitution II). Nothing is written into such a
  frame's page to do so (no attribute, no global the page can see). [verified]
- **FR-497** A click or hover on such a control shall be a real mouse's (FR-478, FR-482) at its
  middle, carried out to the page through each frame's place in its parent, and made only when
  the frame is what the parent shows at that point (and isn't hidden or see-through there), and
  WebKit itself delivered the pointer's move into that frame at that point onto that element;
  with the pointer there, the frame's place is checked again before the press (the page sees the
  pointer come and could draw over the frame), and after it the frame must have taken the press
  at the element. Otherwise nothing is clicked, or the answer says the press went elsewhere, and
  says why (something drawn over the frame, a frame hidden, several frames alike, the frame gone,
  the pointer reaching elsewhere; security review 2026-11-29). [verified]
- **FR-498** Typing and keys on a control in another site's frame shall go as on
  the page (FR-480, FR-481): a field gets FR-497's real click (with all its checks), anything
  else the focus as Tab gives it; Select All first when the field holds something; then a key per
  character. They go only when that very frame (the one WebKit knows by the reference's lasting
  number, not its site) has the page's focus, as WebKit tells it in Latchkey's own world there,
  and the frame's focus is on that control (read by the prototypes' own
  getters, so an element the frame names `activeElement` can't answer for it); checked before
  every key and every character typed, and again before Enter (security review 2026-11-29: a page
  that takes the focus mid-typing got the rest of a card number); otherwise nothing more goes, and
  the answer says how much went and that the focus left it. A key that could open a list's menu
  isn't pressed when the frame doesn't say what has the focus. Typing and keys there take at most
  20 seconds. A date, time or colour field there isn't typed into. Everything typed into such a
  frame is blanked in a problem report (the frame controls whatever would say it isn't a secret).
  Every other action on such a control (a save; choosing, scrolling and files are FR-498b's, and
  logins_fill in a frame of the saved site spec 013 FR-1379's) shall do nothing and say what Latchkey does there; and no key shall be pressed, and no typing start, for
  a control of the page or with no control named while the focus is in another site's frame
  (after a click there, or a Tab or the page's own script that moved it there). A frame of another
  site that takes the focus while the AI types into the page, or presses a key for it, shall get nothing of it: it refuses
  every key not meant for it, typing stops, and the answer says so; one that got rid of Latchkey's script (by
  throwing its document away) gets one character or key at most. While one call types or presses keys in a page, another
  that would is refused and told so. A page that moves the focus among its own fields while the
  AI types takes that text however it likes. [verified]
- **FR-498b** Choosing in a list, scrolling, and attaching files on a control in another site's
  frame shall work as on the page (FR-435, FR-436, FR-437), by the same scripts run in
  that frame in Latchkey's frames world, with the control found only in that world's own list
  (never by an attribute or anything the page or frame can set), in the frame WebKit knows by the
  lasting number the reference carries; scrolling a control's part scrolls within the frame.
  Nothing is written into the frame's page for it. Amends FR-498 for these three. [verified]
- **FR-499** When a page of the AI's in Latchkey's own browser is read from its start while its scripts wait for an answer of its own site, it
  shall be read once the answer came and the page drew it, at most 4 seconds after the reading began; a request still open then
  shall be named in front of the page's text (method, host and path, no query, and how long it waits). [verified]

Amends FR-402, FR-433, FR-434 and FR-440 for Latchkey's own browser, and the edge case of sites that
ignore script-driven clicks; and FR-464 there: an element in a closed menu stays listed and marked,
but a mouse can't reach what doesn't show, so a click on it says to open the menu first (the menu's
button now gets a real click, which a site's "More options" didn't get from a script).

Amended by spec 013 FR-1350 to FR-1355 (decided 2026-11-21): for a site Latchkey holds a saved
password for, while Sign-in is On, FR-441, FR-442 and FR-457 copy none of Safari's cookies (nor a
wider domain's that would reach it), FR-455 and FR-459 keep the page in Latchkey's own browser,
and FR-458 keeps Latchkey's own sign-ins; Latchkey signs in there itself, and uses Safari's
sign-in as these rules say only where its own can't finish.

## Success criteria

- **SC-401** From the phone, the AI reads a page of a site the Owner is signed in to on the Mac. unverified: live-only success criterion: needs the AI on a phone and a site the owner is signed in to in Safari on the Mac
- **SC-402** With Browser Read only, no tool that clicks or types appears (test suite). [verified]
- **SC-403** From the phone, the AI lists the Owner's Safari tabs and reads one of them, and the
  tab the Owner has in front stays in front (2026-11-03). unverified: live-only success criterion: needs the AI on a phone and the owner's real Safari tabs; the parts are tested (FR-424, FR-425, FR-427)
- **SC-404** On the Mac, in a background tab, the AI presses keys, hovers, scrolls, chooses
  from lists, attaches a file, and saves a file into Downloads, and the tab the Owner has in
  front stays in front (2026-11-05). unverified: live-only success criterion: needs the owner's real Safari; the parts are tested (FR-433 to FR-440)
- **SC-405** A page of the AI's that asks to confirm after a click is answered by the AI, not
  frozen; two chats' pages stay apart (unit tests with the real WebKit view; live check
  2026-11-15). [verified]

## Edge cases

- A page shows dialog after dialog: each is held in turn; the AI answers them one by one
  (FR-448). A page that loops on dialogs is closed by the AI (FR-449: closing answers Cancel).
- A chat names a page another chat opened (it can see the names in the list, FR-451): it is the
  Owner's own AI either way, so it works; the names are random so chats don't hit them by
  accident.
- Latchkey restarts: the AI's pages are gone (they are kept only in memory, FR-421); a call
  naming one is told it isn't open.
- The Owner closes the AI's window or tab: the next request opens a new one (FR-418).
- The Owner closes or moves the tab the AI is working in, or opens or closes another tab in its
  window: the AI is told to list the tabs again (FR-429).
- One of the Owner's tabs shows a page Safari lets no script into (an empty new tab, Safari's
  own pages): it is listed, but reading or acting on it says so.
- The Owner moves or closes other tabs in the window that holds the AI's tab: the AI's tab is
  found again by the mark on its page (plan D6).
- The Owner's front window is a private window: the AI's tab opens there, without the Owner's
  logins (Safari's scripting can't tell private windows apart).
- Pages that keep loading or change constantly; very long pages; pages in frames.
- Sites that ignore script-driven clicks: in Latchkey's own browser clicks, keys and hover are a
  real mouse's and keyboard's (FR-478 to FR-482). In the Owner's Safari tabs they stay a
  script's events, so a page that checks for a real keyboard or mouse, or a menu styled to open
  only under a real pointer (CSS `:hover`), doesn't react there; the answer says so, and the AI
  can open the page in its own browser or use computer control when the screen is on.
- A file to save that another site serves and the page may not fetch: Latchkey fetches it
  itself with Safari's cookies (FR-438). A file bigger than 50 MB through the page, or 500 MB
  directly, is refused.
- Safari not running: Latchkey starts it.
- A sign-in form the browser filled in: the AI sees the fields, not the password (FR-410). A
  password a page shows as ordinary text without marking the field is ordinary text.
