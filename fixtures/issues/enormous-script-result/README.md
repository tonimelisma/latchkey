# An enormous script result took gigabytes of memory on a server

## What happened

A page script on a server gave a text of 300 million characters. The answer held 20,000 of them, but Latchkey took in all of it first and
needed 3 GB of memory for a moment, enough to have a small server end other programs. Found by a security review; a page with that much
text would do the same through `document.body.innerText`.

## Ground truth

- Chromium's debugging protocol sends a text value whole; no option of it cuts one.
- chromedp, which reads the protocol, has no limit on a message, and reading one takes about ten times its length in memory.
- Measured on 2026-12-29, Latchkey's own memory at its highest: 3.0 GB for `'x'.repeat(300e6)`. Chromium's main process stayed at 0.2 GB.
- Chromium writes a message's ID first and its session last.

## What we decided, and why

Latchkey reads Chromium's pipe before chromedp does, and holds at most 32 MB of a message. In place of a longer answer it passes on an
error, so the call ends at once, and says that the script ran and shouldn't be run again for its value. A longer event is left out; none that
Latchkey needs gets that long (Chromium cuts a dialog's text itself).

Not chosen: running the script through `eval` to cut its value in the page, since `await`, `const` and pages that forbid `eval` then
behave differently; giving the first 20,000 characters of such a value, which would need the unfinished message to be read.

## Must stay true

- The memory taken doesn't grow with the result.
- The script runs once, the answer says that it ran, and the page can be used afterwards.
- Every other call still gets its answer.

## May change

The limit, the wording, and whether the answer shows the value's start.

## Tests

`linux/internal/browser/pipe_test.go`: `TestAnEnormousResultIsNotTakenIn`, `TestOnlyTooLongMessagesAreReplaced`.
