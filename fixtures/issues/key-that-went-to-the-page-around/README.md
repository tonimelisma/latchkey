# A key for a frame's control was called pressed when the page around it took it

## What happened

In the Mac's own browser a key counted as pressed once any document of the page told of it. When the page around another site's frame
took the focus right before the key, that page told of it, and the answer said it was pressed in the frame. In the same way, a key that a
stalled page told of late could count for the next call's first key. Found by a security review; it wasn't seen in use.

## Ground truth

- Latchkey asks the frame whether it has the focus right before each key. The page around it can still take the focus before the key arrives.
- WebKit says which frame a message came from, by the same number as in its frame tree.
- A page tells of its keys and answers questions in the order they reach it. WebKit holds a key back while the page is still busy with the
  one before, so a second key can come after the answer; Latchkey asks several things before each key, which leaves it no room.

## What we decided, and why

For a frame's control only that frame's word counts (`InputSignal.only`). The key did go to the page; the answer says that it may not
have arrived, as with any lost key, and nothing more is pressed.

Keys not told yet are counted until the page answers something (`InputSignal.answered`). When a key is pressed while some are, that many more must be
told before it counts. Not chosen: refusing keys while a page doesn't answer, since a busy page takes them a moment later.

Typing into a frame says that a character went elsewhere in the page when it did, since it can be one of a card number.

## Must stay true

- A key for a frame's control that the page around it took isn't said to be pressed, and no key follows it.
- A press told late doesn't count for a later key.
- A key that was lost for good doesn't make a later one count as lost.

## May change

The wording, and how Latchkey tells the frames and the keys apart.

## Tests

`macos/Tests/RegressionStolenKeysTests.swift`: `aFramesKeyThatThePageTookIsNotCalledPressed`, `aKeyToldLateDoesntCountForTheNext`.
Their pages are made there, since the frame needs a site of its own.
