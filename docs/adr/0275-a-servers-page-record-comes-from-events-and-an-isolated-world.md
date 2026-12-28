# 0275. A server's page record comes from Chromium's events and Latchkey's own world

- Status: accepted
- Date: 2026-12-28

## Decision

The browser on a server records each page for problem reports, in memory (FR-1446c), from two sources:

1. Chromium's network and log events, of the page and of each frame that runs in another process.
2. Listeners for clicks, keys, sent forms and the keyboard, in the isolated world Latchkey's own script runs in. They are set
   when Latchkey acts in a document, and tell through a function only that world has (`Runtime.addBinding`).

Of a refused script request's answer, at most 64 KB long, it reads the JSON and keeps only values under keys such as `code` and `error` that look like
a name or a number of at most five digits. The rest is dropped at once.

## Why

A sign-in failed on a server on 2026-12-28. The site had answered with the reason, `400` and a code, and the reports held neither that
nor whether the key and the click had arrived.

Nothing of it can be noticed by a page: the events are on in every page chromedp drives, and a page sees neither the
isolated world's listeners nor its function.

## Alternatives

- A script in every new document (`Page.addScriptToEvaluateOnNewDocument` with a world's name): the function doesn't reach that
  world while the Runtime domain is off, and turning it on can be noticed by a page (tried 2026-12-28). So a document tells
  nothing before Latchkey acts in it, and a script's uncaught errors aren't recorded.
- Whole bodies of refusals: they hold names, addresses and tokens.
- No bodies at all, as the Mac does (WebKit gives none): the status alone didn't say why the sign-in failed.
- The page's source and a screenshot at the report, as on the Mac: the calls' answers already hold the page's text and pictures.
