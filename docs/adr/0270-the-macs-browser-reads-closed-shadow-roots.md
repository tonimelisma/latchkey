# 0270. The Mac's browser reads closed shadow roots

- Status: accepted
- Date: 2026-12-27

## Context and problem

Latchkey's own browser on the Mac saw closed shadow roots only in other sites' frames
([ADR 0211](0211-other-sites-frames-in-latchkeys-own-browser.md)). A button or field in one of the page
itself, or of a frame of its own site, wasn't listed (seen 2026-12-27 in a test: no "Press and hold" in the
list), so the AI couldn't use it. The Linux browser lists them since
[ADR 0269](0269-the-linux-browser-reads-closed-shadow-roots.md). Requirement: FR-466a.

## Decision drivers

- What a person can use in the page, the AI can too, with the real mouse and keyboard.
- The page can't notice it.
- A page without such parts isn't read more slowly in a way anyone feels.

## Considered options

### A second reading, in a world of Latchkey's that sees closed roots (chosen)

After the page's own reading, the same script runs in the world that reads other sites' frames
(`OtherFrames.world`) and answers only what is inside closed roots.

- Good: nothing of the page changes; the page's own reading, which finds the page's click handlers, stays.
- Bad: these controls come after the page's others in the list, not in the page's order.
- Failure modes: it is given 3 seconds; then the page is read without these controls, and the log says so.

### The whole reading in that world

- Good: one reading, in the page's order.
- Bad: a control known only by a click handler the page's scripts set shows only in the page's own world.
- Failure modes: such controls would silently be missing.

### Making every root open as the page creates it

- Bad: changes the page's own functions, which a page can notice and break on.

## Decision

The second reading. The maintainer asked that these controls can be used; how was chosen while building it.
Latchkey itself remembers which references are in closed roots, and runs a script for one (choosing, scrolling,
files, a date) in that world; a click, a hold and typing are the real mouse's and keyboard's, as everywhere.

## Consequences

- A reading took about 10 ms more on a page of 2,000 elements and of 50,000 (medians of 15, twice each, in a
  debug build: 1,060 and 1,067 ms before, 1,071 and 1,071 ms after; 1,156 and 1,146 ms before, 1,160 and 1,156 ms after; about 1 s of
  each is the wait for the page to be still).
- The setting is WebKit's own, with no public name. A WebKit without it reads pages as before.
- A sign-in field in a closed root is listed, but logins_fill's scripts run in a world that doesn't see it (read in
  the code, not tried).

## Confirmation

`RegressionServerCasesTests.aButtonInAClosedPartIsListedAndHeld` (FR-466a, FR-478a): in the page, in a frame of its site,
in one inside a closed root, and in another site's frame.

## Retirement proof

WebKit gives the page's own world a way to see closed roots, and the test passes with one reading.

## Reversal plan

Remove `LockedBrowser.addClosedParts` and `closedRefs`; the reading is then the page's own again.
