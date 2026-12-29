# A key that never arrived was called pressed

## What happened

In the Mac's own browser, `key` listed every key it sent as pressed. Whether the page got it was known and not looked at. The same
went for the Backspace that empties a field and the Enter that ends a typing. Found by a security review; it wasn't seen in use.

## Ground truth

- Latchkey asks where the focus is right before each key. The focus can still move before the key arrives.
- Another site's frame refuses keys that aren't for it, unless it threw its document away (`document.open()`), and Latchkey's listeners
  with it. Then nobody tells Latchkey of the key.
- A key that sends the page elsewhere, or that has it ask something, does arrive. Its release may never be told.

## What we decided, and why

A key counts as pressed once its press was told, not its release. The first one that isn't told ends the action, and the answer names it and those
pressed before. So a frame like that gets one key at most, as with typing (ADR 0272).

A page that threw its own document away tells Latchkey of no key either, though it gets them. There the first key ends the action too,
as typing already did; the answer says only that the key may not have arrived, so that it isn't pressed twice.

## Must stay true

- A key whose press wasn't told isn't listed as pressed, and no key follows it.
- The answer says which key it was, and which were pressed before.
- Enter that sends a form is a success. A question that the page asks meanwhile is told as the question, and a page that closes
  itself on a key as closed.

## May change

The wording, and how Latchkey learns that a key arrived.

## Tests

`macos/Tests/RegressionStolenKeysTests.swift`: `aKeyThatNeverArrivedIsNotCalledPressed`, `aKeyThatSendsThePageElsewhereIsPressed`,
`aKeyThatRaisesAQuestionIsToldAsTheQuestion`, `anEnterOrBackspaceThatNeverArrivedIsSaid`,
`aWindowThatClosesOnAKeyIsToldAsClosed`. Their pages are made there, since the frame needs a site of its own.
