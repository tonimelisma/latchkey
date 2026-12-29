# A Chrome for Testing kept the look of a headless browser

## What happened

On a computer whose only Chrome was Google Chrome for Testing, pages in Latchkey's Linux browser read `HeadlessChrome` in the
user agent and a screen of 800 by 600.

## Ground truth

- Chrome for Testing answers `--version` with `Google Chrome for Testing <version>`: the number doesn't follow the name directly.
- Latchkey takes the browser's own major version from that line, and sets no identity when it can't read one.

## What we decided, and why

The words "for Testing" are part of the name that is recognized. It is the same browser, so it gets the same identity as Google Chrome.

## Must stay true

- Every line in `versions.json` gives the major version next to it.
- A program whose line has no known name and version gets no identity: a version is never made up.

## May change

How the line is read, and which other browsers are recognized.

## Tests

`linux/internal/browser/issues_test.go`, `TestChromeForTestingIsRecognized`, reads `versions.json`.
