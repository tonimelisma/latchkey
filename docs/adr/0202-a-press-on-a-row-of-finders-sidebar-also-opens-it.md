# 0202. A press on a row of Finder's sidebar also opens it

- Status: accepted; supersedes DL-357 ([ADR 0186](0186-decision-log-computer-control.md)) for
  the rows of Finder's sidebar only (everywhere else a press on a row still only selects it)
- Date: 2026-11-29

## Context and problem

Since 2026-11-23 (DL-357, FR-515) `computer_act` press on a row of a list, outline or sidebar,
or on a cell or text in one, selects the row through Accessibility (`AXSelected`), with no
pointer: SwiftUI's sidebar rows take no press, and most apps show what their sidebar's selection
names. Finder doesn't: it opens a sidebar folder only on a click, so after the press the row is
selected and the window keeps showing the old folder (seen in the sandbox Mac,
`docs/research/2026-11-25-test-strategy.md` §7). There, Accessibility's `AXOpen` on the row's
cell opened it. The maintainer was asked in [issue #5](https://github.com/tonimelisma/latchkey/issues/5)
("Should a computer-control press on a Finder sidebar row also open it?") and answered yes on
2026-11-29. Requirements: FR-515, FR-517 ([requirements/computer-control.md](../requirements/computer-control.md)).

## Decision drivers

- A press does what a click on that element does (FR-510), so Claude sees the folder it pressed.
- Never more than a click: a press on a file in Finder's window must not open the file (that
  launches an app and brings it forward).
- A tool reports; Claude judges (constitution X): the answer says whether the folder opened.
- Works on a Mac in any language.

## Considered options

### Open after selecting, for Finder's sidebar only (chosen)

- Good: exactly the maintainer's decision; nothing else changes.
- Bad: knows one app by its bundle ID (`com.apple.finder`) and its window's layout.
- Failure modes: a Finder release that moves the sidebar (another nesting) makes the press only
  select again, as before this decision; the sandbox check `computer-sidebar-row` fails on the
  window's folder. If the cell takes no `AXOpen`, the answer says the row is selected and it
  didn't open.

### Open after selecting any row of any sidebar or source list whose cell offers `AXOpen`

- Good: one rule, no app named.
- Bad: no other app is known to need it (their sidebars show their selection), and what `AXOpen`
  does in another app's row is unknown: it might open a document or a window. Finder's own file
  list is an outline too (its rows are files, which a single click only selects), so the rule
  would still need to tell a sidebar from a list, and both are `AXOutline`s.
- Failure modes: a press opens something a click wouldn't.

### Tell Finder's sidebar by its accessibility description ("sidebar")

- Good: reads like what it means.
- Bad: the description is localized ("Seitenleiste", "Barre latérale": Finder's
  `SidebarView.strings`), so it fails on a Mac in another language.

### Keep selecting only, and tell Claude to open the folder another way

- Bad: Claude has no background way to change a Finder window's folder; the maintainer chose to
  open it.

## Decision

After a press selects a row (FR-515), when the app is Finder (`com.apple.finder`) and the row's
outline sits where Finder's sidebar does (outline, scroll area, the window's own split group,
the window: `AppWindowReader.opensAfterSelecting`, read from Finder on macOS 27; the sandbox
image's macOS 26 Finder has its sidebar at the same place, where the check reads it), the press
performs `AXOpen` on the row's cell (or on the row, if it offers it). Finder's list view is an
outline one split group further in, so its rows (files) are only selected. The answer says
"selecting its row and opening it", or "selecting its row; it didn't open (Accessibility error
N)" when `AXOpen` failed, or "(it offers no open)"; any other row selected says "selecting its
row" (`PressOutcome`). Finder opens the folder but answers `AXOpen` with "attribute unsupported"
(-25205), so that answer counts as opened (`AppWindowReader.openOutcome`): in the sandbox Mac on
2026-11-29 the window showed Downloads after it, and stayed on Documents with the `AXOpen` left
out. No pointer moves and no window comes forward: `AXOpen` acts in the window that is already
there (the sandbox's `front-app-unchanged` check passes with it).

## Consequences

- Claude can move a Finder window to a sidebar folder without the pointer.
- Every press that selects a row now says so in its answer.
- Another app found to need the same gets its own decision: the rule names Finder, not sidebars.

## Confirmation

`macos/Tests/RegressionSeamsTests.swift` › `aPressOnARowOfFindersSidebarAlsoOpensIt` (FR-517:
Finder's sidebar opens; Finder's list view, another app's sidebar and an unknown app don't) and
`findersAttributeUnsupportedAnswerToItsOpenIsAnOpen` (FR-517: Finder's -25205 is an open, other
errors aren't), and `macos/Tests/ComputerAppTests.swift` ›
`theAnswerSaysWhetherARowOfFindersSidebarOpened` (FR-517: the answer for each outcome). The
sandbox check `computer-sidebar-row` presses Downloads in a real Finder window showing Documents
and wants the row selected, the window showing Downloads, and the answer saying it opened.

## Retirement proof

Finder opens a sidebar folder when its row is selected through Accessibility (the sandbox check
passes with the `AXOpen` removed), or the maintainer decides a press should only select.

## Reversal plan

Make `opensAfterSelecting` return false (or remove it and `openIfFindersSidebar`), drop FR-517
and the check's folder step; the press then only selects, as under DL-357.
