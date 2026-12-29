# 0272. Another site's frame refuses keys that aren't for it

- Status: accepted; amends [ADR 0220](0220-typing-and-keys-in-other-sites-frames.md) (typing into the page)
- Date: 2026-12-27

## Context and problem

Before typing into the page, Latchkey asked once whether the focus was in another site's frame. A frame could take the
focus after that: in a test, an advertisement-like frame beside an ordinary text field got every character but the first,
with no help from the page, and the answer said the text was typed (2026-12-27). ADR 0220 had left typing into the page
unchecked per character, thinking of a page that moves its own focus. Requirement: FR-498.

## Decision drivers

- Text meant for one site never goes to another.
- Decided from what Latchkey's own world and WebKit know, never from the page's word.
- Typing stays as fast as it was.

## Considered options

### The frame refuses the keys, and each key is sent once the last was taken (chosen)

Latchkey's script in every frame, there before the page's own, cancels each key and text event in a frame the page can't
read, unless Latchkey just named that frame, and tells Latchkey, which stops. Typing also waits for each character to be
told as taken where it was meant to go.

- Good: a frame gets nothing, whenever it takes the focus.
- Bad: a frame can throw its document away and Latchkey's listeners with it.
- Failure modes: such a frame tells Latchkey nothing, so typing ends at the first character; it gets that one.

### Ask WebKit where the focus is before each character

- Bad: the focus can move between the question and the key, and each question takes a trip to the page.

### Leave it, as a page may do as it likes with what is typed in it

- Bad: here the frame does it, not the page.

## Decision

The first. How it is done was chosen while building it.

A frame's permission is a time of day at most 25 seconds ahead, and is taken back when the action ends, also when the
frame can't answer.

## Consequences

- Only one call at a time types or presses keys in a page; a second is refused and told so.
- What a frame writes into itself by script goes in as before.
- Named keys (Enter, arrows) are asked about before each one too: a frame that threw its document away could take
  one between the question and the key. The first key that nobody tells of ends the action (FR-481b), so it gets one at most.
- Typing 150 characters took 4.6 to 4.9 s before and 4.7 to 5.0 s after (debug build).
- A page that throws its own document away with `document.open()` after it loaded isn't typed into, as before: the answer
  says that the page didn't take the keys.

## Confirmation

`RegressionServerCasesTests.aFrameThatTakesTheFocusGetsNothing` (five ways for a frame, inside an editor and beside a
field) and `aFramesOwnFieldStillTakesWhatIsMeantForIt`, and
`RegressionStolenKeysTests` (FR-498).

## Retirement proof

WebKit sends keys to a named frame only, and the tests pass without the script.

## Reversal plan

Remove `stray` and `meant` from `RealInput.counter`, and `LockedBrowser.keys(for:)` and `notStrayed`.
