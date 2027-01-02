# 0290. A page's loading bars are said

- Status: accepted
- Date: 2027-01-02

## Decision

When a page shows loading bars in the window (boxes without words or pictures whose CSS animation never ends), its answer says so and how many,
before the page's text, on a Mac and on a Linux server (FR-499). Latchkey doesn't wait for them.

## Why

A page that searches can say "0 results" beside such bars. A person sees them and waits; the page's text has only the 0, and an AI took it for the
result, for every name on a long list (`fixtures/issues/list-says-0-beside-loading-bars/README.md`). Saying what shows is a tool's part, and
what it means is the AI's ([ADR 0001](0001-constitution.md) X).

## Alternatives

- Waiting for the page's open requests, and naming them: on the real page they were open for 0.3 of 6.7 seconds, and WebKit doesn't tell of a request
  that the page gave up, so search boxes that give one up at each key took 3 seconds longer and were said to wait still.
- Waiting until the bars are gone: some pages keep them for good, and a tool doesn't wait for content.
- Only the page's own marks (`aria-busy`, a progress bar's role): the real page has neither on its bars.
- The AI searching again for whatever wasn't found: twice the work, and the second look can be too early as well.

## Consequences

- One or two bars with the same animation are said only when the page's names for them say what they are, so that an ornament isn't taken for them.
- Bars inside another site's frame or a closed part of the page aren't noticed.

## Confirmation

`PageRequestTests`: `loadingBarsAreSaid`. `issues_test.go`: `TestLoadingBarsAreSaid`.
