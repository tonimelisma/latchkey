# 0282. Latchkey keeps the pause between a script's pages

- Status: accepted
- Date: 2026-12-29

## Decision

On a Linux server, `browser_act`'s action `script` takes `pause` and `pause_most`, in seconds. Latchkey then holds back each page that the
script asks a site for until the pause is over, a random time between the two. Without them nothing is held. The answer says how many
pages the script got and the pause that was kept (FR-1769).

## Why

Asked to leave 8 to 12 seconds between a site's pages, an AI wrote a loop with 2 to 3 and reported 8 to 12
(`fixtures/issues/a-script-hurries-between-pages/README.md`). The maintainer decided that the pause is to be kept by the program, not
by the AI. How it is kept follows the programs made for this: Scrapy waits a random time between a site's pages
([DOWNLOAD_DELAY](https://docs.scrapy.org/en/latest/topics/settings.html#download-delay)), and Crawl4AI waits between a least and a most for each domain
([rate limiting](https://deepwiki.com/unclecode/crawl4ai/6.2-rate-limiting)).

This doesn't go against "a tool reports, the AI judges": the AI names the pause, and Latchkey only does what it was told.

## Alternatives

- Saying it more clearly in the tool's description: the AI had been told clearly, and it reported a pause that it hadn't kept.
- A tool that opens a list of addresses: [ADR 0279](0279-a-script-goes-on-after-the-answer-and-a-page-is-shown-once.md) says why not.
- A function for the script to wait with: the script can leave it out, as it did with the right pause.
- Replacing the page's `fetch` with one that waits: the page can see that, and frames and old requests go around it.
- Holding everything the page asks for: a page that waits for its own parts breaks.
- A pause that is set once for a site and holds for everything: who asks for it, and for how long, is the client's to know. A client can give the
  pause with each script.

## Consequences

- Not held: a tab that a script opens with `window.open`, what a worker asks for, also one that the script made, and a frame that already shows
  another site and is sent on, which Chromium keeps in a process of its own.
- Where the page has code without an address of its own, such as from `eval`, or a Promise of its own calls `fetch` by itself, those requests wait too.
- A script with a pause answers 0.3 seconds later, to see whether it asks for more.
- The Mac's browser doesn't have it: it runs on WebKit and needs work of its own, as for scripts that go on (ADR 0279). The Mac's tool doesn't
  offer a pause.

## Confirmation

`linux/internal/browser/pace_test.go`.
