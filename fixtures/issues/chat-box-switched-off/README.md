# A chat's message box was switched off, and the AI wasn't told

## What happened

In a help chat on a Mac, the AI typed a message into the box and pressed Enter. The answer said that the click landed on
what is drawn over the box. It tried again, then sent its messages by script for the rest of the chat. Its problem
report blamed the panel over the box.

## Ground truth

- While the chat offers answers to choose, the page switches its message box off (`disabled`). The box looks almost the same.
- Something of the chat is drawn over the box at that time.
- A field that is off never takes the keyboard. On the Mac, the whole text and Enter then went to the page itself. A page
  may act on such keys.
- With a field that is off and has nothing over it, the Mac's answer had no warning at all.
- Not observed: whether the panel stays once the box is on. The AI didn't click it again. `?panel` stands for the case
  that it does.

## What we decided, and why

- Typing into a field that is off is refused with that reason, and nothing is typed. The AI can then choose an answer
  first. So are keys meant for a field that is off.
- The list of a page's fields says which are off (`disabled`) or can't be changed (`read-only`), because the box looks
  the same in a picture.
- A field that is on but covered gets the keyboard without a click, since a click lands on what covers it.
- If nothing on the page has the keyboard after that, nothing is typed. If something else took it, typing goes on there on
  a Mac: some boxes open a bigger one to type in. A server refuses that too, as it did before.

A server refused the typing from the start. The Mac did none of this until this issue.

## Must stay true

- Text meant for a field that is off goes nowhere, and the AI learns that the page has switched it off.
- Once the box is on, a message can be typed and sent, with or without the panel over it.

## May change

The wording, how a field that is off is marked in the list, and how the keyboard gets into a covered field.

## Tests

- Linux: `linux/internal/browser/issues_test.go`, `TestAChatBoxThatIsOffGetsNothingAndIsSaid`
- Mac: `macos/Tests/IssueTests.swift`, `aChatBoxThatIsOffGetsNothingAndIsSaid`
