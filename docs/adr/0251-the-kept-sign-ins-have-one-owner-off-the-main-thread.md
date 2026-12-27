# 0251. The kept sign-ins have one owner, off the main thread

- Status: accepted
- Date: 2026-12-26

## Context and problem

Latchkey keeps the cookies its own sign-ins set (FR-1353, [ADR 0153](0153-latchkeys-own-sign-ins.md)).
WebKit says only that some cookie changed, so each change means reading them all. That work ran on
the main thread, matched every cookie with every saved site, worked out each site's registered name
again for each cookie, and wrote the Keychain item for each renewed cookie. With Claude's pages on
busy sites one look took longer than the 300 ms before the next: in a 5-second sample of version
0.8.309, 96% of the main thread's time was this, the settings window couldn't scroll, and macOS
reported 2.1 GB of disk writes in 6.5 hours, this path the largest part. How should it be done?

## Decision drivers

- Nothing Claude's pages do may hold up Latchkey's windows.
- A copy of Safari's cookies is never kept, and what Remove All removed never comes back.
- Keychain calls block, so they don't belong on Swift's shared threads either.

## Considered options

### One owner on its own queue, sites looked up in sets, writes grouped (chosen)

- Good: the work per cookie no longer grows with the number of saved sites; the windows never wait.
- Bad: a crash loses the renewals of the last 30 seconds; Claude then signs in to that site again.

### A persistent `WKWebsiteDataStore`

- Good: WebKit saves the cookies itself.
- Bad: rejected in ADR 0153 and still so: its files are readable by Claude's command line, and it
  would keep the copies of Safari's cookies too.

### Writing only when a page closes or Latchkey quits

- Good: the fewest writes.
- Bad: a crash loses hours of sign-ins.

### The same work, moved to the background

- Good: the smallest change.
- Bad: still a processor core at work for as long as a busy page is open.

## Decision

- `CookieWatch` (main thread) waits until the store has been quiet for 300 ms, at most 2 s after the
  first change, reads it, and begins the next look only when the one before is done with. The
  domains Safari's cookies were copied for are read before and after the store, and both count; an
  answer that comes after the pages closed is dropped.
- `OwnSites`, a value made once per import, holds the sites, their wider domains and their
  registered names in sets.
- `KeptSignIns`, an actor whose executor is a serial queue of its own, decides what is kept, holds
  it in memory, and writes the Keychain item: the first change at once, later ones at most every
  30 seconds, and what waits when Latchkey quits or the Mac goes to sleep. A new store is filled
  from memory, so a page closing or an unlock needs no write.
- `OwnPages` knows whether the store holds the kept sign-ins. Until it does (a new store, an unlock
  that empties and refills it, Sign-in Off or an unreadable item when it was new), what it holds
  is only logged, never kept: a store without them would read as every site having signed Latchkey
  out. The filling is tried again at the next page or change.
- The item is deleted and made anew at each write, not updated in place: an item another program
  planted under its name would keep that program's access. Quitting waits for the last write, so
  only a crash within a write could leave none.
- Remove All waits its turn on that queue, so it comes after every pass begun before it, and drops
  what waited to be written.

## Consequences

- A look that takes more than 100 ms of matching, and a failed write, are lines in Latchkey's log.

## Confirmation

`macos/Tests/OwnSessionsTests.swift` and `macos/Tests/CookieWatchTests.swift` (FR-1356).

## Retirement proof

FR-1353, FR-1354 and FR-1356 are met another way, shown by the same tests.

## Reversal plan

The Keychain item's format is unchanged, so an earlier version reads it as it is.
