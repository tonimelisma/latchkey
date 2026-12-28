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

On a server, typing into a field that is off is refused with that reason, and nothing is typed. The AI can then choose an
answer first. A field that is on but covered gets the keyboard without a click, since a click lands on what covers it.

The Mac does neither yet, and its list of a page's fields doesn't say which are off. What it should do is still open.

## Must stay true

- Text meant for a field that is off goes nowhere, and the AI learns that the page has switched it off.
- Once the box is on, a message can be typed and sent, with or without the panel over it.

## May change

The wording, how a field that is off is marked in the list, and how the keyboard gets into a covered field.

## Tests

`linux/internal/browser/issues_test.go`: `TestAChatBoxThatIsOffGetsNothingAndIsSaid`. None on the Mac yet.
