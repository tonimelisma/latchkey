# A picture of a page couldn't be kept

## What happened

A person wanted a record of what a page showed that day. The AI could see the page as a picture, but no answer said where
the picture was, because it was nowhere: it goes to the AI only. Saving the page gave its HTML, which isn't what the
page showed. The AI then tried to draw the HTML with a program on the Mac, which failed (`program-with-a-sandbox-of-its-own`).

## Ground truth

- A picture that the AI looks at is part of the answer. No file of it was ever made.
- A page's HTML shows something else once it is opened elsewhere, without the sign-in and what the page loaded later.

## What we decided, and why

The AI can save the picture as a file in Downloads, with the action that saves files (`download`, with `screenshot`).
Looking stays without traces on the computer: a file is made only where the AI may save files, and only when it asks for
one. It is the same picture that looking gives, of what shows and not of the whole page.

## Must stay true

- One call makes a picture file of the page as it looks, and the answer names the file.
- It never replaces another file.
- It needs the same permission as saving any other file.
- A page that shows a password or code that Latchkey typed gives no file, and its title doesn't bring one into the
  file's name: a file stays long after the answer is gone.

## May change

The file's name and type, the picture's size, and how the AI asks for it.

## Tests

- Linux: `linux/internal/browser/issues_test.go`, `TestAPictureOfAPageCanBeKept`
- Mac: `macos/Tests/IssueTests.swift`, `aPictureOfAPageCanBeKept`
