# 0241. A window a page opens is another page of Claude's

- Status: accepted
- Date: 2026-12-10

## Context and problem

Latchkey's own browser loaded the address of a new window into the page that opened it. Claude's
page, with what was typed and loaded in it, was gone, and a site that talks to its window (a
sign-in with another account, a viewer it fills) got no window at all.

Requirements: FR-446b, FR-421b, FR-489 ([requirements/browser.md](../requirements/browser.md)).

## Decision drivers

- A site works as in Safari: the opener stays, and the two can reach each other.
- A site can't use windows to get past a guard, to close other chats' pages, or to disturb the user.

## Considered options

### The window is another page of Claude's (chosen)

- Good: WebKit ties the two together as Safari does; Claude names the page it works in as always.
- Bad: each guard kept per page has to cover the page's windows too.

### Keep loading it in the same page, and say so

- Good: nothing new to guard.
- Bad: the opener's state is still lost, and sign-ins that answer their opener still fail.

### Open no window, and give Claude the address

- Bad: the window doesn't know its opener, and a window without an address has nothing to give.

## Decision

- A window opened by the page's script during Claude's action becomes a page. A link made for a new
  window still opens in the same page: Claude asked to go there, and back returns. Outside
  Claude's action no window opens.
- A page and its windows are a `WindowFamily`. They share one web process and can send each other
  elsewhere, so the family, not the page, holds: until when plain HTTP is refused after a
  sign-in; whether a dialog waits (it stops them all, so a script in any of them is answered with
  it); and whose media is paused around an action.
- At most 2 windows in a family, and none when all of Claude's pages are in use: only a page
  Claude opens may take an idle page's place (FR-446a).
- A window starts with Latchkey's own scripts (the clipboard's among them), needs an action in it
  before it plays sound, and may save one file for the action that opened it.

## Confirmation

`RegressionBrowserDTests` (macOS). Without the shared family, the plain-HTTP, limit and dialog tests
fail.

## Retirement proof

Retire when Claude's pages live in a browser with windows of its own.

## Reversal plan

Leave `LockedBrowser.makeWindowPage` unset: no window opens, and Claude is told it was ignored.
