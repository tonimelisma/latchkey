# 0290. A page is read once its site answered what it asked for

- Status: accepted
- Date: 2027-01-02

## Decision

On a Mac, a page of Latchkey's own browser is read when it has stood still and its scripts' requests to its own site are answered, at most 4
seconds after the reading began. What is still open then is named in front of the page's text, with host and path but no query (FR-499).

## Why

A page that searches can say "0 results" above an empty table and stand still until the site answers. It was read after one second without a
change, with no word of the open request, and an AI took the 0 for the result, for every name on a long list
(`fixtures/issues/list-says-0-while-it-searches/README.md`). `PageRequests` already knew of the request
([ADR 0243](0243-a-pages-requests-are-recorded-from-webkits-loader.md)).

Waiting for a request is like waiting for a load: it looks at no content, so the AI still judges what the page means.

## Alternatives

- Only saying it, as a server does (FR-1763): each such page then takes a second call.
- Waiting for every request: ads, counters and requests kept open for news never end.
- Waiting until the list is there: a tool would have to know what a page means.
- The AI searching again for whatever wasn't found: twice the work, and the second look can be too early as well.

## Consequences

- A page that keeps a request open for news is read up to 4 seconds later, only while that request is new.
- WebKit doesn't tell of a request that the page gave up, so one is waited for and named for a while too.
- In a Safari tab Latchkey sees no requests, so nothing changes there.

## Confirmation

`PageRequestTests`: `aListIsReadAfterItsSearchIsOver`, `aListWhoseSearchGoesOnSaysSo`.
