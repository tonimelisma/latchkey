# 0203. A closed page stays in reports for 30 minutes, and a site's cookie changes in a row are one line

- Status: accepted; amends [ADR 0164](0164-everything-for-that-chat.md) and DL-395
  ([ADR 0189](0189-decision-log-problem-reports-to-the-developer.md)) ("gone when the page
  closes" becomes "gone 30 minutes after the page closes")
- Date: 2026-11-29

## Context and problem

The four open problem reports of 2026-11-29 each said "page pXXXX isn't open any more" for
every page: Claude closes its pages before it files a report, and a `PageRecord` died with its
`LockedBrowser`. One report (a site signing out on reload in Latchkey's own browser) can't be
looked into without that page's requests, statuses and the site's cookie changes.

The same reports' machine parts held 83 to 131 log lines, nearly all "X changed sign-in cookies
in Claude's pages" (one site changed its bot-detection cookies about 30 times in a minute). The
reporting Claude called `latchkey_log` to look into a Safari hang and got only those lines.
Requirements: FR-1446, FR-1447 ([requirements/feedback-intake.md](../requirements/feedback-intake.md)),
FR-454 ([requirements/browser.md](../requirements/browser.md)), FR-1444.

## Decision drivers

- Store the minimum (constitution VI): memory only, forgotten afterwards, sent only in a report.
- A report is filed after the work, so what it needs must outlive the work by a while.
- Errors and connection, power and permission events always fit a report's log.
- A tool reports; Claude judges (constitution X): merging changes how often a line is written,
  never what it says.

## Considered options

### Keep the closed page's description for 30 minutes (chosen)

At the close (`OwnPages.close`, also for pages closed unused or giving way), the page is taken out
of the list at once, so no call of Claude's reaches it, then described as a report would describe
it (`LockedBrowser.describe`, each read bounded by 1 s), then discarded. The description (record,
blanked source, cookie names, drawing state, screenshot) plus the time it closed is kept in memory,
at most 10 pages, each forgotten 30 minutes after its close. At most 10 closed pages are being
described (their views alive) at once; one closed beyond that is discarded at once and not kept.
`closeAll` (pause, a level change, the browser turned off) forgets every kept page at once and
discards a page still being described (both from the security review of 2026-11-29: a chat
opening and closing pages quickly, or a pause during a close, must not leave views running).

- Good: the report gets exactly what an open page would have given, blanked by the same code.
- Bad: the view lives a few seconds past the close (its JavaScript keeps running for those reads).
- Failure modes: a page that doesn't answer leaves parts out with a note, as at a report.

### Keep only the record (no snapshot), synchronously at the close

- Good: nothing runs after the close.
- Bad: no source, cookie names or screenshot: the signed-out page itself is missing.

### Describe the pages when Claude files the report, before it closes them

- Bad: Claude closes them first; the tool can't ask it to wait (constitution X).

## Decision

The first option. For the log: a site's sign-in cookie changes in a row are one line
(`CookieWatch.Bursts`), "… changed sign-in cookies in Claude's pages 30 times from 08:00:00 to
08:00:58 UTC: replaced …", with every name changed (at most 12 per kind, then "and N more": a page's scripts may name
cookies for a token); a single change reads as before. A site's
line is written once it has changed nothing for 10 s, at the latest a minute after its first
change, and before the log is read for a report part (`AppModel.reportPart`) or `latchkey_log`
(`LatchkeyLog.entry(beforeReading:)`), so neither waits for the site to go quiet. A lower log
level that reports and `latchkey_log` leave out was considered and lost: the cookie lines are the
evidence for sign-out problems (FR-453, FR-454), and hiding them by default would hide that.
Trimming a part for size (`ReportPart.fit`) now drops the oldest lines other than errors and the
app's, connection's, power's, permissions', keep-awake's and helper's first, and those only after
the pages' screenshots and sources.

## Consequences

- Reports filed after Claude closed its pages carry them, saying when each closed.
- A site's cookie line arrives up to 10 s (60 s while it keeps changing) after its change in
  macOS's log; the activity log has it before any report or `latchkey_log` reads it.

## Confirmation

`macos/Tests/ReportPartTests.swift` › `aClosedPagesRecordIsStillInTheReport`,
`aClosedPageIsForgottenAfterItsTime`, `atMostTenClosingPagesLiveAtOnce`,
`errorsAndConnectionLinesOutlastBrowserLines`;
`macos/Tests/CookieWatchTests.swift` › `aBurstOfChangesIsOneLine`,
`aSiteThatNeverStopsIsToldOncePerMinute`, `aPageChurningItsTokenLogsOneLine`;
`macos/Tests/LatchkeyLogTests.swift` › `heldBackLinesAreWrittenBeforeReading`.

## Retirement proof

Claude files reports before it closes its pages (then nothing needs keeping), or the maintainer
decides a closed page must leave nothing at once.

## Reversal plan

In `OwnPages.close`, discard instead of `keepClosed` and drop `closed`; in `CookieWatch.look`,
record `seen.changes(now:)` directly and drop `Bursts`; restore FR-1446's "dropped when the page
closes".
