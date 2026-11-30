# 0215. Typing and keys in other sites' frames

- Status: accepted
- Date: 2026-11-29

## Context and problem

Since [ADR 0211](0211-other-sites-frames-in-latchkeys-own-browser.md), Latchkey's own browser lists
the controls of other sites' frames (references like `f1e3`) and clicks and hovers them with the
real mouse; everything else on such a reference was refused (FR-498). Pages need more: a payment
form's fields, an embedded sign-up form (issue #22). The checks around typing (`PageRecord.secretField`,
`RealInput.focused`, the Select All when the field holds something) ran in the page's main
frame, which can't see into another origin's frame. This ADR covers typing and keys; choosing,
scrolling, files and logins_fill there stay refused for now (issue #22 keeps them). Requirement:
FR-498 (rewritten).

## Decision drivers

- What works for a person in Safari is Latchkey's to make work (CLAUDE.md).
- A key meant for one frame must never go to another, decided from what WebKit itself knows,
  never from the page's word (`.claude/rules/secrets-and-pages.md` 1).
- Nothing written into another site's page (ADR 0211).
- Typing on the page isn't checked per character; frames needn't be stricter for plain text.

## Considered options

### Real keys, after a checked focus: WebKit's focused frame by its lasting number, and the element in the frame's world (chosen)

- Good: the same real keys as on the page; the frame is identified by WebKit (`_isFocused` over
  the frame tree, `_handle.frameID`), the element by the frames world's own map, so the page can't
  make Latchkey type into a frame or element it chose; nothing is written into the frame's page.
- Bad: one more private WebKit name in the path (`_isFocused`, already used by FR-498's guard);
  where WebKit lacks it, focus can't be told and typing in frames is refused (fails closed).
- Failure modes: the page or frame moves the focus mid-typing: the text goes where the focus went,
  as on the page; keys (checked per key) and Enter (checked again) don't.

### Setting the value from a script in the frame

- Bad: not a keyboard (input masks and sites that watch key events break, as Bank A did on the
  page, 2026-11-21); writes a value no person could.

### Keep refusing

- Bad: embedded forms can't be filled at all, though a person in Safari fills them.

## Decision

`LockedBrowser.type` and `press` on a frame reference: `focusFrameElement` runs `RealInput.spot`
in the frame (`frameSpot`, which refuses a date, time or colour field there with its own words);
a field gets FR-497's verified click (`clickFrameElement`), anything else `focus()` from the
frames world (`OtherFrames.focusScript`); then `frameHasFocus`: `OtherFrames.focus(of:)` must be
`.frame(id:)` of that very frame, and `OtherFrames.holdsFocus` (through closed shadow roots) must
say the frame's focus is on the element. Typing: the frame's `secretField` answer (failing closed)
decides whether the text is blanked in a problem report; Select All when filled; real keys; Enter
only after `frameHasFocus` again. Keys: `frameHasFocus` before every key; the one-line list check
asks the frame. A refusal goes to the browser log with why (in the page, another frame, another
element, unknown). Keys and typing for a page control, or with no control named, still refuse
while the focus is in another site's frame.

## Consequences

- Claude can fill an embedded form's fields in Latchkey's own browser.
- A page can still take text typed into its frame by moving the focus between characters (as on
  the page): plain typing isn't a secret's path; logins_fill is.

## Confirmation

`macos/Tests/RegressionOtherSiteFrameTests.swift` (page at 127.0.0.1, frame at localhost):
`typingIntoAFieldOfAnotherSitesFrameTypesThere`, `keysGoToAControlOfAnotherSitesFrameClaudeNames`,
`nothingIsTypedWhenThePageTakesTheFocusFromTheFrame`, `scrollingInAnotherSitesFrameIsRefusedAndSaysWhatWorks`,
and the earlier FR-498 tests (FR-498).

## Retirement proof

WebKit gives a public way to send keys into a given frame, or ADR 0211 is retired.

## Reversal plan

Remove the frame branches of `type` and `press` and `focusFrameElement`/`frameHasFocus`; `pointerOnly`
refuses them again.
