# 0220. Typing and keys in other sites' frames

- Status: accepted; typing into the page is amended by [ADR 0272](0272-a-frame-refuses-keys-that-arent-for-it.md)
- Date: 2026-11-29

## Context and problem

Since [ADR 0211](0211-other-sites-frames-in-latchkeys-own-browser.md), Latchkey's own browser lists
the controls of other sites' frames (references like `f1e3`) and clicks and hovers them with the
real mouse; everything else on such a reference was refused (FR-498). Pages need more: a payment
form's fields, an embedded sign-up form. The checks around typing (`PageRecord.secretField`,
`RealInput.focused`, the Select All when the field holds something) ran in the page's main
frame, which can't see into another origin's frame. This ADR covers typing and keys; choosing,
scrolling, files and logins_fill there stay refused for now. Requirement:
FR-498 (rewritten).

## Decision drivers

- What works for a person in Safari is Latchkey's to make work (CLAUDE.md).
- A key meant for one frame must never go to another, decided from what WebKit itself knows,
  never from the page's word (`.claude/rules/secrets-and-pages.md` 1).
- Nothing written into another site's page (ADR 0211).
- What a frame keeps from its page (a card number) must not flow to the page: a frame is stricter
  than the page, where typing isn't checked per character.

## Considered options

### Real keys, after a checked focus, asked of the frame itself in Latchkey's world (chosen)

- Good: the same real keys as on the page; the frame is the one WebKit knows by the reference's
  lasting number (`_handle.frameID`), and in Latchkey's isolated world there WebKit's own
  `Document.prototype.hasFocus` says whether it has the page's focus and the world's own map
  says the element, so the page can't make Latchkey type into a frame or element it chose;
  nothing is written into the frame's page; one script per check, answered at once.
- Bad: a frame that doesn't answer stops the typing (5 s).

### WebKit's focused frame from its frame tree (`_isFocused`) before every key

- Bad: on GitHub's Mac runner the tree (`_frames:`) didn't answer within 5 s, so keys were refused
  at random (CI, 2026-11-30); it stays the guard for keys with no frame control named (FR-498).
- Failure modes: the page or frame moves the focus mid-typing: the character on its way may land
  where the focus went (the browser's own order); nothing after it goes, and the answer says how
  many went.

### Setting the value from a script in the frame

- Bad: not a keyboard (input masks and sites that watch key events break, as some sites'
  do); writes a value no person could.

### Keep refusing

- Bad: embedded forms can't be filled at all, though a person in Safari fills them.

## Decision

`LockedBrowser.type` and `press` on a frame reference: `focusFrameElement` runs `RealInput.spot`
in the frame (`frameSpot`, which refuses a date, time or colour field there with its own words);
a field gets FR-497's verified click (`clickFrameElement`), anything else `focus()` from the
frames world (`OtherFrames.focusScript`); then `frameFocusLost`: `OtherFrames.holdsFocus`, run in that
very frame, must say WebKit gives it the page's focus (`hasFocus`) and its focus is on the element
(through closed shadow roots) (read with `OtherFrames.activeElement`, the prototypes'
getters, so a frame's `<img name=activeElement>` can't answer). Typing: the text is always kept to
be blanked in a problem report (the frame controls every attribute that would say it isn't a
secret); Select All when filled; then per character `frameFocusLost` and one real key; Enter only
after `frameFocusLost` again; at most 20 s. Keys: per key, the one-line list check asks the frame
(no answer refuses a key that opens a menu), then `frameFocusLost` right before the key; at most
20 s. The security review of 2026-11-29 found that one check before the typing let a page that
takes the focus on the frame's first character get the rest of a card number
(`thePageTakingTheFocusMidTypingGetsNoneOfTheText` was red so: the page's field held
"111111111111111"). A refusal goes to the browser log with why (in the page, another frame, another
element, unknown). Keys and typing for a page control, or with no control named, still refuse
while the focus is in another site's frame.

## Consequences

- Claude can fill an embedded form's fields in Latchkey's own browser.
- Typing into a frame costs a focus check per character (a frame-tree question and a script in
  the frame): slower than on the page.

## Confirmation

`macos/Tests/RegressionOtherSiteFrameTests.swift` (page at 127.0.0.1, frame at localhost):
`typingIntoAFieldOfAnotherSitesFrameTypesThere`, `keysGoToAControlOfAnotherSitesFrameClaudeNames`,
`nothingIsTypedWhenThePageTakesTheFocusFromTheFrame`, `thePageTakingTheFocusMidTypingGetsNoneOfTheText`,
`keysStopWhenTheFocusLeavesTheControlInTheFrame`, `savingFromAnotherSitesFrameIsRefusedAndSaysWhatWorks`,
and the earlier FR-498 tests (FR-498).

## Retirement proof

WebKit gives a public way to send keys into a given frame, or ADR 0211 is retired.

## Reversal plan

Remove the frame branches of `type` and `press` and `focusFrameElement`/`frameFocusLost`; `pointerOnly`
refuses them again.
