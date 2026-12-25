# 0243. A page's requests are recorded from WebKit's loader

- Status: accepted
- Date: 2026-12-24

## Context and problem

A problem report of 2026-12-21 had a shop's checkout stop working in Latchkey's own browser: a
button did nothing, a page stayed without its content, and ten minutes later it worked again. The
report held the requests and could not say whether the shop refused any of them. The recorder took
requests from the page's resource timing entries, and WebKit has no `responseStatus` there (macOS
27.2: the property doesn't exist), so every request, refused or not, was recorded without a status.
Older events of a busy page had also made room for newer, ordinary ones.

Requirements: FR-1446, FR-1446a, FR-1446b
([requirements/feedback-intake.md](../requirements/feedback-intake.md)).

## Decision drivers

- The next report tells a refused request, a failed one, one never answered and one never made apart.
- Recording never changes how a site behaves, and a page can't tell (the maintainer: "Hidden world").
- Nothing of a request's content, and no query value, goes into a report.

## Considered options

### WebKit's own resource load delegate (chosen)

`_setResourceLoadDelegate:` tells the app of each request sent and how it ended, with its status.

- Good: nothing in the page is asked or replaced; also covers scripts and stylesheets, and requests
  the page may not read the answer of (they come as failed, as the page sees them).
- Bad: a name without a public counterpart, which a macOS update may drop. Latchkey already uses
  such names (ADR 0211); without this one the recorder falls back to the timing entries.
- Bad: WebKit doesn't tell of a request the page itself gave up, so a request without an end is
  recorded as "no answer yet, or given up by the page".

### Wrap the page's `fetch` and `XMLHttpRequest`

- Bad: changes the page's own functions, which a site can notice and which can change what it does.

### A proxy between the browser and the network

- Bad: would have to break TLS, and changes the connection every site sees.

## Decision

- `PageRequests` is the delegate; `PageRecord` keeps its events. Bodies and headers are never read; an
  error is kept as its domain and code, as its message may hold the address.
- The address kept is the one the page asked for, not where a redirect led (its path may carry a
  token), cut to 2,000 characters before it is taken apart. Of the requests without an end the newest
  200 are kept, and at most 100 a second that came fine and 100 that did not are recorded; the rest count as dropped.
- Addresses inside an error's or a failed promise's text lose their query's values too.
- Pages and frames stay with the navigation delegate, which already records how each load ends.
- Pictures and fonts that came fine, and other sites' frames' requests that came fine, are left out.
- What went wrong has 200 places of its own beside the 300 for the rest.
- Failed promises are recorded from the hidden world, which WebKit tells of them on macOS 27.2. Only
  text is read: a reason that is a string, or an error's own message when it is plain text. No getter or
  method of the page's runs. A reason a page wraps in a Proxy could notice the reading, as it
  notices WebKit's own. WebKit doesn't mark the event as its own, so a page can make one up, as it
  can throw any error; the limits on events hold.

What stays unseen: words a page writes only to its console, and a step a page skips without any
error. The record then shows that no request was made.

## Confirmation

`PageRequestTests` (macOS): a refused, a limited, a failed and an unanswered request, each kind's name,
no query value or body, and that reading a failed promise runs none of the page's code.

## Retirement proof

Retire when WebKit gives a request's status to the app by a public name, or in its timing entries.

## Reversal plan

Make `PageRequests.available` false: the recorder lists requests from the timing entries again.
