# 0221. Choosing, scrolling and files in other sites' frames

- Status: accepted
- Date: 2026-11-29

## Context and problem

Issue #22: in Latchkey's own browser, a control of another site's frame (`f1e3`, ADR 0211) took only
a click and a hover; choosing in a list, scrolling and attaching files there were refused (FR-498),
because their scripts run in the page's world and find the control by the `data-latchkey`
attribute, which Latchkey doesn't write into other sites' frames. An embedded form (a payment form's
country list, a document upload) needs them. Requirement: FR-499b.

## Decision drivers

- What works for a person in Safari is Latchkey's to make work (CLAUDE.md).
- Nothing written into another site's page (ADR 0211).
- Decide from what Latchkey itself knows, never the page's word (`.claude/rules/secrets-and-pages.md` 1).

## Considered options

### The same scripts, run in the frame in the frames world, finding the control in that world's map (chosen)

- Good: one script per action for page and frame (`inFrame` swaps only how the control is found);
  the frames world is isolated from the page and the frame, so neither can change the script, its
  answer, or which element it acts on; the frame is the one WebKit knows by the reference's lasting
  number; nothing is written into the frame's page.
- Bad: the events a script sends are untrusted, as on the page (the same as FR-435 to FR-437 there).
- Failure modes: the frame is gone or reloaded: the reference names nothing ("missing"); a frame
  that doesn't answer: refused after 10 s.

### Write `data-latchkey` into the frame and run the page's scripts there

- Bad: writes into another site's page (a check may watch its markup); the frame could move the
  attribute to another element.

### Real mouse and keys for these too

- Bad: a list's menu and the file panel need the screen (FR-484), which Latchkey never uses.

## Decision

`PageScripts.choose`, `scroll` and `attach` take `inFrame`; with it the control comes from the
frames world's own map (`frameTarget`: `window.__lkFrame.refs`, read as the window's own property,
only while connected). `LockedBrowser.choose`, `scroll` and `attach` on a frame reference call
`actInFrame`, which finds the frame by its lasting number (`otherFrame`), runs the script there with
`inFrame` (10 s), and answers as `act` does; a dialog the frame's script showed meanwhile is
answered as held (`dialogHeld`), as on the page. The answer and the activity log name the frame's
site (`frameSite`): a chosen option or an attached file goes to that site, not the page's.
Saving (download) and scripts in such frames stay refused. A check that the person is human is a frame like any other here ([ADR 0244](0244-a-human-checks-controls-work-like-any-others.md)). (Security review 2026-11-29: the dialog
was said as "the frame didn't answer"; the log named only the page's site; elements named like the
world's globals are tested to name nothing.)

## Consequences

- An embedded form's list, scrolled part and file field work in Latchkey's own browser.
- Scrolling "the page" through a frame control scrolls that frame's own content.

## Confirmation

`macos/Tests/RegressionOtherSiteFrameActionsTests.swift` (page at 127.0.0.1, frame at localhost):
choosing (and the list's options when one isn't there), scrolling a part, attaching a file read back
by the frame, saving refused, a dialog the frame's list shows, an old reference in a new frame
page, and no attribute of Latchkey's in the frame's page, with elements named `__lkFrame` and
`refs` in it, and the same actions in a human check's frame (FR-498, FR-499b, FR-499a).

## Retirement proof

ADR 0211 is retired, or WebKit gives a public way to act on elements across frames.

## Reversal plan

Remove the `inFrame` branches of `choose`, `scroll`, `attach` and `actInFrame`; `pointerOnly` refuses
them again.
