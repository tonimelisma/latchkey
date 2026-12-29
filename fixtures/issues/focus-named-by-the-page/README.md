# What has the focus was said in the page's words

## What happened

After pressing keys, the Mac's answer says what has the focus: the element's kind and its reference. Both were said as the page has
them, so a page could put its own words into Latchkey's line. Found by a security review; it wasn't seen in use.

## Ground truth

- A tag can have nearly any name, and Latchkey kept whatever reference the page already had in `data-latchkey`. So the page's list
  could also show words as a reference, one that another element has, or one of another site's frame (`f1e2`), where an action would then go.
- `page.html` moves the focus, on a key, to an element that does both.

## What we decided, and why

As with what covers a control (`cover-that-ends-its-quote`), and by the same script (`PageScripts.said`): only a standard tag and a
reference of Latchkey's shape are said, else "element". The answer on a saved sign-in had a check of its own for this; now it uses this one.

A reference that a page has is kept only in Latchkey's shape for the page's own elements, and when no other element has it.

## Must stay true

- A reference names one element, and is never the page's words or a frame's reference.
- Nothing that the page wrote is in what the answer says of the focus.
- The answer still says that something has the focus.

## May change

The wording, and which tags are standard.

## Tests

`macos/Tests/IssueTests.swift`: `whatHasTheFocusIsntSaidInThePagesWords`, `aPageDoesntChooseItsReferences`.
