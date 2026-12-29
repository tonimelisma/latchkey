# A window that asked at once took the call's whole time

## What happened

In Latchkey's browser on a server, a click opened a window that asked something (a `confirm`) right away. Now and then the click ran out its 26
seconds, and the answer named neither the window nor its question. On a busy computer it was 13 of 216 runs.

## Ground truth

- A window that a page opens usually runs in the page's own process. While a question waits, that process answers nothing, so the
  page that opened the window can't be read either.
- Chromium's main process still answers then. It reports a question only to a connection that had `Page.enable` before the question came.
- Latchkey's own connection to a window is a row of steps that need the page's process. It could be late in two ways: the
  question came before `Page.enable`, and was never reported (5 of the 13), or after it, and Latchkey knew the question but still
  waited for the connection's remaining steps (8 of the 13).
- On a busy computer the main process itself can take 100 to 400 ms to answer.
- Chromium can hold a new tab at its start (`waitForDebuggerOnStart`), also while the page is still in the step that opens it. Only the
  connection that holds the tab can let it go. The page's process answers nothing about a tab that is held.

## What we decided, and why

Chromium holds each new tab until a window that a page opened has a second connection that needs only the main process. That one
hears the window's questions and carries the answers. The usual connection is made as before, and a waiting question no
longer holds up the answer to the AI.

Making the second connection without holding the window was tried and not chosen: 4 of 216 runs on a busy computer still failed.

## Must stay true

- Whenever a window asks, the answer to the action that opened it, or the next look, names the question and the window's page,
  well within the call's time.
- The question is told once, and gets the AI's answer. An alert is told once.
- After the answer, the window and the page that opened it both work.

## May change

How the window's questions are heard, and the wording.

## Tests

`linux/internal/browser/issues_test.go`, `TestAWindowsFirstQuestionIsHeard`, clicks a button for each entry of `pages.json`;
`parity_test.go`, `TestAWindowThatAsksIsTold`.
