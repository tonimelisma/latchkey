# What covers a control could end its own quote

## What happened

When something is drawn over the element the AI names, the Mac's answer says what: its reference, its kind, and its first words in
«». A security review found that a page could close the « » itself, so that what followed read as Latchkey's own words. It wasn't
seen in use.

## Ground truth

- A page chooses all three: the words, the kind (a tag can have nearly any name), and the reference
  (Latchkey keeps one that the page already has in `data-latchkey`).
- `page.html` does it with each of them, over a button and over a frame.

## What we decided, and why

One script (`PageScripts.over`) says it for the page and for a frame. « and » in the words become a space, as in Latchkey's other
quotes; a reference that hasn't Latchkey's shape isn't said, nor a tag that isn't a standard one. Quoting all of it was not chosen: the reference is there for the
AI to use.

A server isn't concerned: it quotes the words with every quotation mark in them escaped.

## Must stay true

- Nothing that the page wrote stands outside the quote, whichever of the three it is in, over an element and over a frame.
- The answer still says that something else is drawn over the element, and its words.

## May change

The wording, the marks used, and how much of the words is quoted.

## Tests

`macos/Tests/IssueTests.swift`: `whatCoversAControlCantEndItsQuote`.
