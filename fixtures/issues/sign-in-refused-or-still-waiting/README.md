# A sign-in was refused, or still waiting, and nobody could tell which

## What happened

Two things on one sign-in page. The site showed only "something went wrong", and the problem report held no more than that
text, so its reason couldn't be found afterwards. And after a press whose answer took seconds, the AI was told that the page
"may not have taken" the click, though it had.

## Ground truth

- The site's answer to the page's own request holds a reason as a code (`refusal.json`). The page doesn't show it.
- The same answer can hold the person's address and a number that may be a sign-in code.
- Some requests take many seconds, and until then the page looks exactly as before.
- A field can hand the keyboard to another element as soon as it gets it.

## What we decided, and why

A report holds the page's events in order: what took each click and key, each request with its status, and the error codes
in a refusal. Codes only, never the message or a bare number, since those can be private. While a request has no
answer, the AI is told that the site hasn't answered yet, and what it waits for; whether to wait is the AI's choice. A
server's script errors aren't recorded, because a page can notice the listening.

## Must stay true

- A report says which element took a click or key, which request followed, and the site's error code.
- It holds no typed text, address, password, token or possible sign-in code.
- A click whose request is still open isn't called lost.

## May change

The record's layout and names, further kinds of events, how long a page is kept, and the wording of the answers.

## Tests

`linux/internal/browser/record_test.go`: `TestAReportSaysWhatAPageDidWithClicksAndKeys`,
`TestAClickTheSiteHasntAnsweredIsNotCalledLost`. The test's server gives `/check` the refusal and never answers `/slow`.
