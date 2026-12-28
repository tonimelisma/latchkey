# A click that opened a window was called one that did nothing

## What happened

On a Mac, the AI clicked a help page's chat button. The answer named the page of the chat's new window, and also said
that nothing on the page had changed, that the page might not have taken the click, and to try a key or a script next.

## Ground truth

- The chat opens in a window of its own. The page with the button stays exactly as it was.
- Doing what the answer advised would press the button again.

## What we decided, and why

A click that brought something the answer tells of anyway (a window, a dialog, a saved file) did something. So nothing is
said of a page that didn't change, and the click doesn't count as trouble in a problem report. A server did so already.

## Must stay true

- The answer names the new window's page.
- It doesn't say that the click may have done nothing.

## May change

The wording, what a new window's page is called, and what else the answer holds.

## Tests

- Linux: `linux/internal/browser/issues_test.go`, `TestAClickThatOpenedAWindowDidSomething`
- Mac: `macos/Tests/IssueTests.swift`, `aClickThatOpenedAWindowDidSomething`
