# 0228. Web content in Latchkey's own browser loads plain HTTP as Safari does

- Status: accepted
- Date: 2026-11-30

## Context and problem

Latchkey's own browser (`LockedBrowser`, a `WKWebView` in the app) refused every site by name
over plain HTTP: "The resource could not be loaded because the App Transport Security policy
requires the use of a secure connection" (issue
[#34](https://github.com/tonimelisma/latchkey/issues/34)). The app's Info.plist set no
`NSAppTransportSecurity` keys, so App Transport Security's defaults applied to its web content
too: plain HTTP refused for names with a domain (`printer.lan`, `intranet.example.com`,
`app.localhost`), allowed only for IP addresses, `localhost`, unqualified names and `.local`. Safari opens such
sites, so a router's, printer's or NAS's page, or an intranet site, opened in Safari and not in
Claude's pages while the Mac is locked or in the background browser. Whatever Safari opens and
Latchkey doesn't is Latchkey's bug (CLAUDE.md).

## Decision drivers

- Load pages as Safari does.
- Keep the app's own connections (the relay's WebSocket, Sparkle's feed and downloads, pairing)
  under App Transport Security: they only ever go to HTTPS.
- No new path for a secret to reach a page it shouldn't.

## Considered options

### `NSAllowsArbitraryLoadsInWebContent` (chosen)

- Good: Apple's key for exactly this: it lifts ATS for content loaded in web views only, and
  makes the system ignore `NSAllowsArbitraryLoads` for everything else. WebKit's own protections
  stay: mixed-content blocking in HTTPS pages, `Secure` cookies never sent over plain HTTP.
- Bad: the app's own fetches of a page's file (`BrowserDownloads.fetchDirect`, for a file the
  page itself can't fetch) still refuse a plain-HTTP name: a follow-up (see Consequences).

### `NSAllowsLocalNetworking`

- Bad: adds nothing on current macOS (unqualified names and `.local` already load); a public or
  intranet site with a domain, and `.localhost`, stay refused, and Safari opens those.

### `NSAllowsArbitraryLoads`

- Bad: lifts ATS for the app's own connections too, which never need it.

### `NSExceptionDomains` per site

- Bad: the sites are the Owner's and unknown in advance.

## Security review (2026-11-30)

A review subagent read the change against `.claude/rules/secrets-and-pages.md`. What the key
allows: a page in Latchkey's own browser may be loaded over plain HTTP, so a network attacker
can read or change it, and, by injecting into any plain-HTTP page Claude opens, redirect it to
`http://` any site. Latchkey's store is in memory and has none of the HSTS Safari learned, so
"as Safari does" doesn't hold for what Latchkey carries into the page. Findings and what was done:

- Medium: copies of Safari's cookies kept Safari's flags, so one without `Secure` would go to an
  attacker-chosen `http://` address. Fixed: every copy is `Secure` (`SafariCookies.httpCookie`);
  an intranet page that needs a non-Secure Safari cookie over plain HTTP opens signed out.
- Low-medium: logins_fill typed only on an https page, but the button Claude names could send
  its form to a plain-HTTP address. Fixed: when the button's `formaction`, or its form's action,
  is plain HTTP, nothing is typed (`PageScripts.pressSends`; the page can only make this refuse).
- Low: a cookie a plain-HTTP answer set for an own site could be kept on disk as Latchkey's own
  sign-in (`OwnSessions.keep`). Fixed: only `Secure` cookies are kept.
- Info: a plain-HTTP page's downloads can be tampered with in transit; they keep the quarantine
  mark and the per-action limits, as from any site. No change.
- Unchanged and checked: the app's own connections (`URLSession`: the relay, Sparkle, pairing,
  `fetchDirect`) stay under ATS; an HTTPS page's plain-HTTP scripts and frames stay blocked by
  WebKit as mixed content; `SafariBrowser.normalize` makes a bare name https; nothing in Latchkey
  trusts a page more or less for its scheme.

## Decision

`macos/App/Info.plist` sets `NSAppTransportSecurity` › `NSAllowsArbitraryLoadsInWebContent` to
true, with the three fixes of the security review above.

## Consequences

- FR-421b; `PlainHTTPTests` opens `http://printer.localhost:<port>/` in Latchkey's own browser
  and checks the app's own `URLSession` still refuses it; `SafariCookiesTests`,
  `OwnSessionsTests.aCookieWithoutSecureIsNotKept` and
  `SignInFillTests.aFormThatSendsToPlainHTTPGetsNothingTyped` hold the review's fixes.
- A file Latchkey saves itself with `fetchDirect` from a plain-HTTP name still fails under ATS;
  filed as a follow-up issue.
