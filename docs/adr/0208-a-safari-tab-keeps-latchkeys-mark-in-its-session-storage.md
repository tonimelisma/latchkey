# 0208. A Safari tab keeps Latchkey's mark in its session storage

- Status: accepted; refines [ADR 0065](0065-claudes-page-as-a-tab-in-the-owners-window.md) (how a
  tab is known again)
- Date: 2026-11-29

## Context and problem

Safari gives a tab no stable id. The tab Claude works in (one of the owner's tabs it picked, or a
Safari tab of Claude's own) is known by its window, its position, the window's tab count, and a
mark: a random token Latchkey's script defines on the page's `window` before every script it
runs. A new page loses the mark. Unmarked pages are taken only while they show an address
Claude's own click, typing or back was loading, under the 2026-10-29 security reviews' rules.

So a problem report of 2026-11-29 lost the owner's tab twice: after the site's own "Save & next"
(a form sent, then a redirect within the site) and after `location.reload()`. Each time Claude
had to list the tabs and pick the same tab again. The maintainer asked for the options to be
researched and the recommendation built (2026-11-29). Research and both measurements:
[research/2026-11-29-chats-scripts-and-tabs.md](../research/2026-11-29-chats-scripts-and-tabs.md) §3.

## Decision drivers

- Never act in a tab that isn't surely Claude's (FR-429): better lose the tab than use another.
- Decide only from what Safari or Latchkey's own checks say, never from what a page claims
  (`.claude/rules/secrets-and-pages.md` rule 1).
- Never disturb the user (Constitution IV): nothing the owner sees changes.

## Considered options

- **Safari's hidden tab `pid`** (WebContent process). Built first, then dropped after the
  security review and a second measurement. After a tab closed, a new tab of the same site got
  its process. A tab's old process went to the next tab of that site. A popup shares its
  opener's process. So `pid` can't tell a tab from its replacement.
- **Any same-site page at the tab's place.** Takes the owner's new tab put in its place.
- **Keep losing the tab.** Costs a call each time and reads as a failure.
- **Also keep the mark in the tab's session storage (chosen).** HTML keeps session storage
  per top-level browsing context and origin. It survives reloads and the site's next page in
  that tab, and a new tab starts without it.

## Decision

- `PageScripts.tabMark` also writes the token into the tab's `sessionStorage`, under the token
  itself, so no name tells a site's scripts about Latchkey.
- `PageScripts.tabCheck` answers:
  - `yes` for the page's own mark;
  - `kept` when only the session storage holds it, and the page has no `window.opener` (a window
    a page opened starts with a copy of its opener's session storage);
  - `no` otherwise.
- `TabSurvey.pick` takes a `kept` tab only at the tab's place, only while the window has as many
  tabs as before (a duplicate whose original was closed changes the count; automated security
  review of the change), and never for closing. When more than one surveyed tab carries the mark
  (yes or kept, as with a duplicated tab), it takes none.
- The acting script's own check accepts `kept` only when `locate` passes `kept` in its address
  list, which it never does for closing.
- The screenshot's switch back to the owner's front tab accepts `kept` as well: it only restores
  the tab the owner had in front, and refusing it would leave the owner's view changed.
- A storage that throws or was replaced gives `no`, as before.
- The token stays in that tab's session storage until the tab closes: a random value, invisible
  to the owner, and a new one for each pick.

## Consequences

- The owner's tab and Claude's own Safari tabs survive a site's form redirects, reloads and its
  other pages on the same origin, with no new call.
- Another origin (`www.` to `online.`) still loses the tab unless Claude's own navigation was
  loading it.
- Closing a tab known only by its session mark is refused until a read marks its page again (any
  `browser_look` does).
- A page could copy the token into its own tabs, as it could the old mark. Then two tabs carry it
  and the pick is lost.

## Confirmation

- `macos/Tests/BrowserOwnerTabTests.swift`:
  - `theOwnersTabKeepsItsMarkOnItsOrigin`: a form redirect and a reload keep the tab, which then
    closes.
  - `anotherOriginOrAnotherTabIsLeftAlone`: another origin, and a new same-site tab in its place.
  - `copiesOfTheMarkAndClosingVouchForNothing`: a duplicated tab, and closing on the session mark.
  - `aScriptThatGoesElsewhereLosesTheOwnersTab`: another origin.
- `macos/Tests/BrowserTabTests.swift` › `marksThePageAndChecksOnlyYesOrNo`, in a real WebKit
  view: kept on its origin, not on another, not in another tab, not with an opener, and no
  Latchkey name in the storage.

## Retirement proof

Safari's scripting gains a stable tab id. Then the tab is known by it, and the mark is no longer
needed.

## Reversal plan

Remove the session storage line from `tabMark` and the `kept` answer from `tabCheck`: tabs are
lost after a new page again, as before.
