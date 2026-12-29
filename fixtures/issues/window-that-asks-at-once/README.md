# A window that asked at once took the call's whole time

## What happened

On a Linux server, a click opened a window that asked something (a `confirm`) right away. Now and then the click ran out its 26
seconds, and the answer named neither the window nor its question. On a busy computer it was 13 of 216 runs.

## Ground truth

- A window that a page opens usually runs in the page's own process. While a question waits, that process answers nothing, so the
  page that opened the window can't be read either.
- Chromium's main process still answers then. It reports a question only to a connection that had `Page.enable` before the question came.
- Latchkey's own connection to a window is a row of steps that need the page's process. It could be late in two ways: the
  question came before `Page.enable`, and was never reported (5 of the 13), or after it, and Latchkey knew the question but still
  waited for the connection's remaining steps (8 of the 13).
- In `pages.json` the page works for 300 ms after it opens the window, so the connection is late every time, on any computer.

## What we decided, and why

As soon as Chromium tells of a window that a page opened, it gets a second connection that needs only the main process. That one
hears the window's questions and carries the answers. The usual connection is made as before, and a waiting question no
longer holds up the answer to the AI.

Holding every new window until it is connected to was tried and not chosen: only the connection that holds a window can let it go, the
library Latchkey uses can't send over that one, and any delay in Latchkey would stop the page. So a window that asks within the
few milliseconds the second connection takes still isn't heard.

## Must stay true

- When a window asks 300 ms after it opened, though its process was busy all that time, the answer to the action that opened it, or the next look, names
  the question and the window's page, well within the call's time.
- The question is told once, and gets the AI's answer. An alert is told once.
- After the answer, the window and the page that opened it both work.

## May change

How the window's questions are heard, and the wording.

## Tests

`linux/internal/browser/issues_test.go`, `TestAWindowsFirstQuestionIsHeard`, clicks a button for each entry of `pages.json`;
`parity_test.go`, `TestAWindowThatAsksIsTold`.
