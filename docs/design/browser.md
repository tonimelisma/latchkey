# Browser control: design

GOVERNS: `macos/App/Browser/`

Spec 005's plan. What it must do: [requirements/browser.md](../requirements/browser.md). Each decision Dn is an ADR, linked
where the decision stood.

Derived from `docs/requirements/browser.md`; evidence and low-level choices in `docs/research/2026-10-22-browser.md`.

## D1. Tools

Decision record: [ADR 0060](../adr/0060-tools.md).

## D2. Safari through Apple Events

Decision record: [ADR 0061](../adr/0061-safari-through-apple-events.md).

## D3. Reading and acting

Decision record: [ADR 0062](../adr/0062-reading-and-acting.md).

## D4. Setup and errors

Decision record: [ADR 0063](../adr/0063-setup-and-errors.md).

## D5. Levels

Decision record: [ADR 0064](../adr/0064-levels.md).

## D6. The AI's page as a tab in the Owner's window (2026-10-29)

Decision record: [ADR 0065](../adr/0065-claudes-page-as-a-tab-in-the-owners-window.md).

## D7. While the Mac is locked: a browser of Latchkey's own (FR-420 to FR-422, decided 2026-11-02)

Decision record: [ADR 0066](../adr/0066-while-the-mac-is-locked-a-browser-of-latchkeys-own.md).

## D8. The Owner's tabs and windows (decided 2026-11-03)

Decision record: [ADR 0067](../adr/0067-the-owners-tabs-and-windows.md).

## D9. A page's own dialogs (FR-432, decided 2026-11-03)

Decision record: [ADR 0068](../adr/0068-a-pages-own-dialogs.md).

## D10. Keys, hover, scrolling, lists, files, and pictures without the screen (2026-11-05)

Decision record: [ADR 0069](../adr/0069-keys-hover-scrolling-lists-files-and-pictures-without-the.md).

## D11. The AI's pages in Latchkey's own browser, by name, with dialogs the AI answers (2026-11-15)

Decision record: [ADR 0070](../adr/0070-claudes-pages-in-latchkeys-own-browser-by-name-with-dialogs.md).

A page holds one address, and calls to it may overlap. Each load a call starts gets the page's next
number (`LockedBrowser.loads`, and the same in `SafariBrowser` for a Safari tab of the AI's); a call
remembers the number its page has and checks it when the load ends and after reading. An action's is
its `PageTurn`, checked also right before each click, key and script, as an action waits before and
between them and references like e12 exist on most pages; `acted` says whether any of it reached the
page. Another number means another call loaded over it: the call answers `Failure.replaced`, never
with that page (FR-445b). Calls aren't queued: eight loads one after another wouldn't fit a call's 27 seconds.

What a page asked the network for is recorded by `PageRequests` (WebKit's loader) into its
`PageRecord` ([ADR 0243](../adr/0243-a-pages-requests-are-recorded-from-webkits-loader.md)).
A page's loading bars are counted by the script that reads it (`bars`, the same in `PageScripts.read` and the Linux program's `page.js`) and said
before its text (FR-499, [ADR 0290](../adr/0290-a-pages-loading-bars-are-said.md)).

## D12. Sign-in cookies in Latchkey's log (FR-453, FR-454, 2026-11-15)

Decision record: [ADR 0071](../adr/0071-sign-in-cookies-in-latchkeys-log.md).

## D13. Signed-in sites in Safari while unlocked (FR-455 to FR-459, 2026-11-15)

Decision record: [ADR 0072](../adr/0072-signed-in-sites-in-safari-while-unlocked.md).

## D14. The background browser by default, Safari to watch, and pages' own saves (FR-474 to FR-477, 2026-11-24)

Decision record: [ADR 0073](../adr/0073-the-background-browser-by-default-safari-to-watch-and-pages.md).

## D15. Real mouse and keyboard in Latchkey's own browser (FR-478 to FR-489, 2026-11-25)

Decision record: [ADR 0074](../adr/0074-real-mouse-and-keyboard-in-latchkeys-own-browser.md).

## D16. Each call's own limit and steps (FR-490 to FR-492, 2026-11-29)

browser_look and browser_act run inside `BrowserCapability.bounded` (`Browser/BrowserCall.swift`):
27 s from the call's arrival (its `CallSteps` clock, started in `RunningCalls.start`) on
`CallLimit.clock`; at the limit the steps still running and whether a step marked `acts` had
begun are read first (`Deadline.first`'s `givingUp`, which also closes the call to acting
steps), then the work is cancelled, so work that ends when cancelled can't end its steps before
the answer names them ([ADR 0226](../adr/0226-a-calls-answer-at-its-limit-reads-its-steps-before-the-work-is-cancelled.md)),
and the call is answered with that step chain. Steps come from `CallSteps`
(`App/CallSteps.swift`), a task-local list `AppModel.handle` sets around every call: Safari's
scripts are named in `SafariBrowser.call` (`Script.stepName`: tab survey, do JavaScript, tab pick,
…) inside the named page script (click script, typing script, reading the page, page stamp),
each `osascript` run has its "Automation check" and "osascript" steps (`OSAScriptRunner`), and
Latchkey's own browser names its view, kept sign-ins, Safari's cookies, loading, the real input
and the page's saves. A wait that polls (a load, a script's result, a download, the page's own
work) is one folded step. `ScriptError.timedOut(Unanswered)` says which step of a script didn't
answer and after how long. Decision record: [ADR 0209](../adr/0209-browser-calls-answer-by-their-own-limit-and-keep-their-steps.md).

## D17. One Automation check at a time, and the Mac's state (FR-493 to FR-495, 2026-11-29)

With the lid closed and no display on, Safari's main thread stopped for minutes, and
`AEDeterminePermissionToAutomateTarget` waited on it ([research](../research/2026-11-29-safari-apple-event-wedge.md)).

- **One check at a time.** `OSAScriptRunner` asks `AutomationChecks` (`App/AutomationChecks.swift`)
  instead of asking macOS itself. It holds one check in flight per app.
  - A call shares that check until the check is the script's limit old.
  - A call after that is answered at once (`Unanswered.earlier`, with the check's age as
    `after`).
  - The blocked check clears itself when it finally returns, and logs its time when it took over
    3 s.
- **The Mac's state.** A hung check, or a script past its limit, logs the Mac's state with it
  (`MacConditions.now`: lid, displays on, locked, memory pressure, the app's process and how long
  it has run). `Unanswered.lidClosed` lets the answer say "The Mac's lid is closed".
- **The tab list.** `SafariBrowser.listTabs` finds the AI's tab again through `Deadline.first`
  with `relocateLimit` (5 s). When that runs out, the list comes back with no tab marked.
  - A finding that answers after it was abandoned, or after another pick, changes nothing
    (`locate` checks cancellation and the pick's token after its survey).
  - The mark goes on only when the list's window has as many tabs as the finding saw.

Decision record: [ADR 0210](../adr/0210-one-automation-check-at-a-time-and-the-macs-state-when-safari-hangs.md).

## D18. Other sites' frames in Latchkey's own browser (FR-496 to FR-498, 2026-11-29)

`OtherFrames` (`Browser/OtherFrames.swift`) reads the frames the page's own reading can't reach
(another origin, or inside one) through WebKit's frame tree (`_frames:`), in a world of
Latchkey's that sees closed shadow roots (`latchkey-frames`), after the page's own reading in
`LockedBrowser.page(offset:)`: controls with references `f<frame>e<n>`, kept in that world, never
written into the frame's page; labels end with the frame's site as WebKit names it. Click and
hover on such a reference: `RealInput.spot` in the frame, then the frame's place found in each
parent (`OtherFrames.place`: size and origin, and what the parent shows there) up to the page,
then the pointer moves there and the press is made only when WebKit's own move reached the frame
at the element's point (`OtherFrames.moveRecorder`). Typing and keys on such a reference
(`LockedBrowser.typeInFrame`, `press`): the focus is put there (`focusFrameElement`: the verified
click for a field, `focus()` in the frames world otherwise), and keys go only while that frame
(by WebKit's lasting number) says, in the frames world, that it has the page's focus and its focus
is on the element (`frameFocusLost`, [ADR 0220](../adr/0220-typing-and-keys-in-other-sites-frames.md)).
Choosing, scrolling and files on such a
reference (FR-498b): `PageScripts.choose`, `scroll`, `attach` with `inFrame`, which find the control
in the frames world's own map, run in that frame by `LockedBrowser.actInFrame`
([ADR 0221](../adr/0221-choosing-scrolling-and-files-in-other-sites-frames.md)). Other actions on
such a reference are refused. Why: a control in another site's frame inside closed shadow roots
([ADR 0211](../adr/0211-other-sites-frames-in-latchkeys-own-browser.md)).

A click's `hold` (FR-478a) is the same press, let go later (`RealInput.press`), so it keeps every
check a click has. The AI names the seconds: Latchkey doesn't watch the page for when it is enough.
Right after the press Latchkey asks its own listeners which document took it (`OtherFrames.tookPress`;
in another site's frame `reached`), rather than predicting it: a page can hide what it draws on top.
Twice a second `LockedBrowser.holding` pauses the page's sound and checks that the document that took
the press is still there; a hold cut short lets go outside the page, so it is no click on what is there by then.
At most 15, so the call still ends within its limit.

Typing into the page (FR-498, [ADR 0272](../adr/0272-a-frame-refuses-keys-that-arent-for-it.md)): `RealInput.counter`,
in every frame before the page's own scripts, cancels each key and text event in a frame the page can't read,
unless `LockedBrowser.keys(for:)` just allowed that frame (until a time of day, taken back when the action
ends), and tells `InputSignal.strayed`. `active(keys:)` lets one call at a time type in a page. `RealInput.type` sends a
character only once the one before was told as taken where it was meant to go down. Named keys go on only while each one's
press was told (`RealInput.arrived`, FR-481b): by the frame they are for (`InputSignal.only`), and beyond the presses that a stalled page
may still tell of (`late`, none once it answered anything).

Closed shadow roots of the page and its site's frames (FR-466a, [ADR 0270](../adr/0270-the-macs-browser-reads-closed-shadow-roots.md)):
`LockedBrowser.addClosedParts` reads them after the page's own reading, in the frames world, with
`PageScripts.read(closedOnly:)`; `closedRefs` holds their references, and `world(for:)` runs a script on one there.

A page that asks something while the button is down (FR-478b): `held` tells every page of the family
(`RealInput.asks`), which ends the wait for the button's release, so the call answers with the question.

## D19. A script without an end (FR-463c, 2026-12-27)

`LockedBrowser.run` calls `stopScript` when its call is given up. A page that then doesn't answer within 3 seconds has
its web process ended and `shownAddress` loaded, outside the call's steps, which take no action any more. Scripts of
later calls wait for that (`stopping`); one that opens an address waits only for the script's end (`scriptEnded`). Decision record:
[ADR 0271](../adr/0271-a-script-without-an-end-is-stopped-with-its-web-process.md).

## D20. One tab survey per action in a Safari tab (FR-492a, 2026-11-29)

`SafariBrowser.javaScriptInTab` reuses the action's last survey of Safari's tabs (`surveyed`)
until the AI's acting script ran, the tab moved, a script failed, or 2 s passed; each script
still checks the tab itself before it runs. A click compares its answer with the page read as it
is (`current()`), with no wait for the page's own work first. Why: a click in an
owner's tab took 8.8 s in the sandbox Mac, and 5.5 s after. Decision record:
[ADR 0218](../adr/0218-one-tab-survey-per-action-and-no-wait-before-a-clicks-comparison.md).

## D22. Private references and no page-visible state (2026-12-27)

Latchkey's own offscreen browser keeps element references in a `WKContentWorld` of its own
(`latchkey-ui`), as map entries from reference to element and back. It does not write
`data-latchkey` attributes or counters into the page, keeps its clipboard policy in the page world (`RealInput.noClipboard`), and keeps its MutationObserver state
out of the page's `window`. Its own Secure cookies are kept encrypted with a Keychain-held key
(ADR 0273); Safari-copied cookies and other site storage are never persisted. Real
Safari keeps its existing attribute-based page scripts. The shared page scripts use the private
maps when the main frame is marked private (`window.__latchkeyPrivate`) and the old attributes
otherwise.

## D21. Plain HTTP in Latchkey's own browser (FR-421b, 2026-11-30)

The app's Info.plist sets `NSAppTransportSecurity` › `NSAllowsArbitraryLoadsInWebContent`: web
content in Latchkey's own browser loads plain-HTTP sites by name as Safari does (a router's,
printer's or NAS's page, an intranet site), while the app's own connections (the relay,
Sparkle's feed) keep App Transport Security's defaults. A file Latchkey saves itself
(`BrowserDownloads.fetchDirect`, one the page may not fetch) from a plain-HTTP address comes as
a download of a web view of its own (`PlainHTTPFetch`: a store in memory, no cookies, the same
limits), as `URLSession` can't reach it
([ADR 0229](../adr/0229-a-plain-http-file-latchkey-saves-comes-through-a-web-view.md)). What Latchkey
carries into a page stays off plain HTTP: every copy of Safari's cookies is `Secure`, only
`Secure` cookies are kept as Latchkey's own sign-ins, and logins_fill types only on an HTTPS page
of the saved site, never when the button it presses sends its form to a plain-HTTP address
(`PageScripts.pressSends`), and from the moment it types, for 90 s, no frame of the page may go
to plain HTTP (`LockedBrowser.refusePlainHTTP`, in the navigation delegate, redirects included). Decision record:
[ADR 0228](../adr/0228-web-content-in-latchkeys-own-browser-loads-plain-http-as-safari-does.md).

## Testing

A stand-in script runner answers like Safari: open, read (page JSON), click, type, missing
element, closed window, the JavaScript setting off, refused addresses (FR-409) both through
`browser_open` and through `browser_read` with a url. Tool list per level. The page script
itself is checked by running it in a WebKit view (`WKWebView`) on a fixed page in the tests,
including a form with filled-in secret fields whose values must not appear anywhere in the
answer (FR-410).

For a tab (D6), a stand-in Safari with windows and tabs records which tabs ran which script:
the AI's tab opens behind the Owner's, is found again after the Owner closes a tab before it, is
never replaced by an Owner's tab in its place (also at the same address), comes forward for a
screenshot and goes back (also when the shot fails), closes when idle (also after a restart), and
the setting switches between tab and window, an Owner's tab slides into the AI's place between
the survey and the action (for reading, opening, screenshot, and closing), Latchkey's own scripts
keep running past the navigation allowance, and a click goes to another site. The Owner's tabs
never run a script of the AI's, get the mark, load a page, close, or come forward.
`TabSurvey.pick` has its own table of cases; the mark is checked in a WebKit view. The mark is
also in the tab's session storage, under the token itself, so a later page of the same origin
in that tab answers `kept` (FR-429a, ADR 0208): taken at the tab's place only, never with an
opener, never with a second marked tab, never for closing. Every new
AppleScript compiles (`ScriptSyntaxTests`).

For the Owner's tabs (D8), the same stand-in Safari lists every window's tabs, picks one,
reads, clicks, types, runs a script, goes back, takes a picture, and closes it while the tab in
front stays in front; a tab that moved, closed, or was replaced between picking and acting is
left alone and the AI is told to list again; opening a page goes back to the AI's own tab;
30 minutes unused forgets the pick; while locked the list and a picked tab still go to Safari, and a silent Safari is said plainly. The tools' answers name the
tab and mark the list as the websites'.

The stand-in Safari times notes as real Safari does (2026-10-29): a link's and back's note never
arrives (the page is gone first), a button's arrives only to the acting script's wait, a
script's only in its own run. Tests: a same-site link, a link to another site (since
2026-11-01: the clicked link's address counts on any site), a button, and back keep the tab; a
note of another site and a script that navigates lose it; a note in the click script's own run
counts. The WebKit view checks the note taken in the script's own run, `null` on a page
without the note, and the addresses the click and back scripts answer. Paging: a page like
the Wikipedia article stays within the AI's result size and names the offset, and a url with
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

What only real Safari can show was checked by a script (retired 2026-11-26, spec 016 D5; nothing
automated has checked it since the sandbox Mac was removed,
[ADR 0259](../adr/0259-no-virtual-mac-and-a-small-docker.md)): Latchkey's own `SafariBrowser`
against real Safari, in a window the check opens and closes, never touching the Owner's: a same-site
click keeps the tab and the new page reads (and back, and a second click), a cross-site click keeps
it (since 2026-11-01), a script's navigation loses it as designed, a long page comes in parts with a
working offset, and (2026-11-03) another tab of the check's own window is listed, picked, read,
clicked, and closed while the tab in front stays in front. With `LATCHKEY_READ_OWNER_TAB=1` it also
lists the Owner's real tabs and reads one (reading only). It runs from a terminal that may control
Safari, not from the test host: the test host is its own app to macOS, and its first Apple Event to
Safari opens an Automation prompt, during which Safari answers no window or tab scripting from
anyone (seen 2026-10-29: the prompt waited behind the locked screen and blocked every Safari
script).

## Constitution check

| Article | Status |
|---|---|
| I. Outbound only | Pass |
| II. Fail fast | Pass: 25 s script deadline, 15 s page wait; a file saved through the page waits at most 20 s, one Latchkey fetches at most 20 s (and only when the page answered sooner) |
| III. Disabled means nonexistent | Pass |
| IV. Good macOS citizen | Pass: real events only into Latchkey's own never-shown view, never the screen or the pointer, the window counted as front only during the AI's call (D15); Apple Events with the Owner's consent; the Owner turns on Safari's setting; WebKit's public API while locked (Safari's cookie file is read under Full Disk Access; its format is undocumented) |
| V. Self-hostable | Pass |
| VI. Store the minimum | Pass: the window id, and for a tab its position, count, address, and token, deleted when it closes; the Owner's tab the AI works in, in memory only; while locked, a copy of Safari's cookies in memory only, dropped at unlock; a long page script (an attachment) in a 0600 file removed right after; saved files go to the Owner's Downloads, where he keeps them |
| VII. Test-first | Planned |
| VIII. Simplicity | Pass: AppleScript and a page script; no driver or extension; in Latchkey's own browser AppKit's own events handed to the view (D15) |
| IX. Open source | Pass |
