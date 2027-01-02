# A list said 0 beside its loading bars

## What happened

The AI looked up a long list of names on a website, in Latchkey's own browser on a Mac. Each page said "Results (0)" above a table without
words, so the AI wrote down "nothing" for every name. The site was still working on each search.

## Ground truth

- While it works on a search, the page says 0 for that very search (its title has the new name already, so the 0 isn't left from an earlier
  or an empty one) and shows pulsing gray bars in the table's rows. A person sees the bars and waits. The page's text has only the 0.
- When it is done it shows the results, or 0 with "nothing found" in words.
- Measured on the real page: the 0 stood for 0.4 seconds on a calm Mac and for 1.5 to 7 seconds on a busy server. The request to
  the site was open for about 0.3 seconds of that; before it the page got itself ready, and after it drew the results. Both times of the
  reading that misled the AI the Mac was busy too.
- The bars are boxes without words, hidden from screen readers, with a CSS animation that never ends. Nothing else marks them.

## What we decided, and why

A page's answer says when loading bars show in the window, and how many, on a Mac and on a Linux server. It is what a person sees, and the
AI judges what it means. Latchkey doesn't wait for them: some pages keep such bars for good.

Against:
- Waiting for the page's open requests, and naming them: on the real page they are open for a small part of the time. WebKit doesn't tell
  of a request that the page gave up, so a search box that gives one up at each key took 3 seconds longer and was said to wait still.
- Telling the AI to search twice for whatever wasn't found: twice the work, and the second look can come too early as well.

## Must stay true

- While the bars show, the answer says so before the page's text.
- Once they are gone, it doesn't.
- A click that only brings up the bars changed the page: the answer doesn't say that nothing changed, or the AI presses again.
- An ornament that moves, or bars far down the page that nobody sees, aren't called loading bars.

## May change

The wording, and how the bars are recognized.

## Tests

`macos/Tests/PageRequestTests.swift`: `loadingBarsAreSaid`. `linux/internal/browser/issues_test.go`: `TestLoadingBarsAreSaid`.
