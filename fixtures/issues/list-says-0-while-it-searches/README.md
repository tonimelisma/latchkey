# A list said 0 while it was still searching

## What happened

The AI looked up a long list of names on a website, in Latchkey's own browser on a Mac. Each page said "0" above an empty table, so the AI
wrote down "nothing" for every name. The site was still searching, and nothing in the answers said so.

## Ground truth

- While its search runs, the page shows the number 0 and a table with empty rows, and doesn't change. When the answer comes it shows the
  results, or says in words that nothing was found.
- The search is the page's own request to its site. The page's document has long finished loading by then.
- On a Linux server the answers named the open request, and the AI looked again and got the results.
- How long that site's search took on the Mac wasn't measured.

## What we decided, and why

A page of Latchkey's own browser on a Mac is read only when its own scripts' requests to its site are answered, for at most 4 seconds. If one
is still open then, the answer says so and names it. This judges nothing that the page shows: an open request is a fact, like a load.
Requests to other sites don't count, and old ones aren't waited for, because some sites keep one open all the time.

Against: telling the AI to search twice for whatever wasn't found. It doubles the work, and the second look can come too early as well.

## Must stay true

- The results are in the answer when the site gives them within a moment.
- Otherwise the answer says that the site hasn't answered yet.
- Each answer comes within a bounded time, also when the site never answers.

## May change

The limits, the wording, and how the open request is noticed.

## Tests

`macos/Tests/PageRequestTests.swift`: `aListIsReadAfterItsSearchIsOver`, `aListWhoseSearchGoesOnSaysSo`.
