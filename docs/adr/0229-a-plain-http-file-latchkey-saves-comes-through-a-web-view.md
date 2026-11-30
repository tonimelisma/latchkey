# 0229. A plain-HTTP file Latchkey saves itself comes through a web view

- Status: accepted
- Date: 2026-11-30

## Context and problem

[ADR 0228](0228-web-content-in-latchkeys-own-browser-loads-plain-http-as-safari-does.md) lets
web content in Latchkey's own browser load plain HTTP and keeps the app's own connections under
App Transport Security. `BrowserDownloads.fetchDirect` saves a file the page may not fetch
itself (another site's) with `URLSession`, so from a plain-HTTP name it failed with "The
resource could not be loaded because the App Transport Security policy requires the use of a
secure connection", while Safari saves it (issue [#54](https://github.com/tonimelisma/latchkey/issues/54)).

## Decision drivers

- Save what Safari saves.
- Keep ATS on the app's own connections (`NSAllowsArbitraryLoadsInWebContent` makes the system
  ignore `NSAllowsArbitraryLoads`, so `URLSession` can't be let through anyway).
- Nothing of the Owner's over plain HTTP (FR-421b).

## Considered options

### A download of a web view of Latchkey's own, for plain HTTP only (chosen)

- Good: WebKit's networking is web content, which ADR 0228's key covers; `WKWebView.startDownload`
  gives the response (status, type, disposition, final address) and writes to a file of
  Latchkey's. A store in memory and no cookies: every copy of Safari's cookies is `Secure`, so none
  would go over plain HTTP anyway. HTTPS keeps `URLSession` with Safari's cookies, unchanged.
- Bad: a second way to fetch; a web view per save (main thread, short-lived).

### HTTP over `NWConnection` by hand

- Bad: redirects, chunked bodies, compression and proxies to write and keep right.

### Leave it refused

- Bad: Safari saves it; whatever Safari does and Latchkey doesn't is Latchkey's bug.

## Decision

`fetchDirect` sends a plain-HTTP address to `PlainHTTPFetch.fetch`: a web view with a
non-persistent store and Safari's user agent starts a download into a temporary file; an answer
of 400 or more, a file over the limit, or 20 s without the end gives up with nothing left behind.

## Consequences

- `PlainHTTPTests.latchkeySavesAFileFromAPlainHTTPName` and
  `aPlainHTTPFileThatNeverEndsIsGivenUpAtTheLimit`.
- The size limit is checked when the file has arrived, as `URLSession`'s path does.
