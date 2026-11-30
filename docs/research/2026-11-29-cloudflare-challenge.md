# Cloudflare's managed challenge in Latchkey's own browser (2026-11-29)

Two problem reports of 2026-11-29 (Mac app 0.8.266, Mac unlocked): a newsletter service's
dashboard, behind Cloudflare's managed challenge, stayed on "Performing security verification"
in Latchkey's own browser (the off-screen WebKit view, `LockedBrowser`), so the saved sign-in
couldn't be typed; moved into Safari, where the owner was signed in, the page worked. The second
report added that Latchkey's log showed the site set `cf_clearance` in Claude's pages at about
the moment the page was closed, and asked whether the check clears by itself. Rule (CLAUDE.md):
what works in Safari and not here is Latchkey's bug; find what the view does differently.

The decision is [ADR 0211](../adr/0211-other-sites-frames-in-latchkeys-own-browser.md);
requirements FR-496 to FR-498.

## Method

A probe program (not in the repository) made a WebKit view exactly as `LockedBrowser.view()` and
`LockedBrowser.holder(for:)` make it: a memory-only data store, Safari's user agent, a borderless
window at (-30 000, -30 000) with alpha 0, ordered back, WebKit's occlusion check off, the
private `_webView:getWindowFrameWithCompletionHandler:` answered with a browser window at the
top left of the screen, and AppKit mouse events handed to the view as `RealInput` hands them.
A user script in a world of its own, in every frame, reported every 3 s what the page can see;
the navigation delegate logged every main-frame and frame response with its status and
`cf-mitigated` header; the cookie store was listed every 5 s. Runs on this Mac (macOS 27.0.1,
Safari 27.0.1), against the service's public sign-in page only: no account, no sign-in.

## What the view gives the challenge, against Safari

| Signal | Latchkey's own view (measured) | Safari | Differs? |
|---|---|---|---|
| User agent | `Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0.1 Safari/605.1.15`, the same in the challenge's frame | Safari's own string (Latchkey builds it from Safari's installed version) | no |
| Client hints | `navigator.userAgentData` absent; no `Sec-CH-UA` | Safari sends none either | no |
| `navigator` | platform MacIntel, vendor Apple, `webdriver` false, 5 plugins and 2 MIME types (the PDF viewer), `pdfViewerEnabled` true, 8 cores, languages en-US, cookies on, `localStorage`, IndexedDB, service workers and WebAssembly present | not measured (no script is run in the owner's Safari from a test); the same WebKit gives these | none seen |
| Screen and window | screen 1512 × 982, available 1452 × 949 at (0, 33); window 1280 × 990 outer, 1280 × 900 inner, at the screen's top left | a real window's | no (FR-467's answers) |
| Visibility | `visibilityState` "visible", `hidden` false, from the first report to the last | "visible" in a front tab | no |
| Focus | `document.hasFocus()` false between Claude's calls | true only in the front window | as a Safari window behind another app's (FR-483) |
| Animation frames | 60 a second in the page, about 23 a second in the challenge's frame | Safari also throttles a cross-origin frame the user hasn't touched | no |
| Timers | a 250 ms interval late by at most 3 ms in the page, 23 ms in the frame, after the first second's script work | — | no |
| Cookies and storage | a fresh, memory-only store: no `cf_clearance`, no history with the site | the owner's Safari has the site's cookies and a session | yes, by design (FR-1350: Latchkey's own sign-in for this site) |
| Private Access Token | no token request seen in the frame's resources | Safari answers Cloudflare's PAT challenge when it can | not established (Cloudflare: a PAT only spares some challenges, and the visitor otherwise goes on to the challenge page as usual) |
| A click | a trusted AppKit click passed it (below) | a person's click | no |

## What happened

1. The page answered 403 with `cf-mitigated: challenge` and loaded Turnstile's frame from
   `challenges.cloudflare.com`. After its first checks (about 2 s) the frame drew an
   interactive widget: a checkbox "Verify you are human". The frame's title stayed "Checking
   your Browser…" throughout.
2. **Claude couldn't see the checkbox.** The page keeps the frame in a closed shadow root:
   from the page's own world neither `querySelectorAll('iframe')` nor a walk through open shadow
   roots finds it; only a 896 × 68 box with nothing readable in it. Inside the frame the checkbox
   is in a closed shadow root again. `PageScripts.read` lists frames of the page's own site
   only, so the list held only the page's "Cloudflare" and "Privacy" links (as both reports
   show), and Claude had nothing to click. A person sees the box and ticks it.
3. **Nobody clicking: the challenge times out and starts again.** Over 200 s with no click, at
   about 125 s the store got `cf_clearance` and `cf_chl_rc_ni` for the site and the page loaded
   again (a reload), answered 403 with `cf-mitigated: challenge` again, and showed the same
   widget. That is the `cf_clearance` the second report saw near the close: it didn't let the
   page through.
4. **A real click passes it.** The probe's mouse (an AppKit move to the box, a press and a
   release, as `RealInput.click` makes them) on the checkbox at the 12 s mark: within 0.9 s the
   page loaded again with 200 and the service's sign-in page ("Log in"), and the store held
   `cf_clearance`. So nothing in the view's signals stops the challenge; what failed was that
   the click was never possible.

The fresh store is why the challenge asks for a click at all, while Safari, with the owner's
cookies for the site, never saw it. Keeping Safari's cookies out of this site's pages is decided
(FR-1350), so the challenge will keep coming for a fresh page, and Claude must be able to pass it
as a person does.

## Ways to let Claude click it

- **A click at a point Claude reads off a screenshot** (a new `x`, `y` for browser_act). General
  (canvas, maps, closed widgets), but a new argument in the tool's schema, which is the
  maintainer's to decide, and Claude has to think of taking a screenshot of a page whose list
  shows nothing to click.
- **WebKit's accessibility tree** sees what is drawn, across frames and shadow roots. In-process,
  the view's accessibility children are a single remote group with no children: the tree lives
  in the web content process and isn't walkable from the app without the Accessibility API on
  itself.
- **WebKit's frame-coordinate conversion** (`-[WKWebView _convertRect:fromFrame:toMainFrameCoordinates:]`,
  `_convertPoint:…`): present on macOS 27, but WebKit is removing both (WebKit pull requests
  74986 and 76620, "returning wrong results in certain situations"), so not a base to build on.
- **The frame tree, a world that sees closed shadow roots, and the frame's place found in its
  parent** (chosen). `-[WKWebView _frames:]` gives every frame with its `WKFrameInfo` and a
  lasting number (`_handle.frameID`); the public `evaluateJavaScript(_:in:in:)` runs a script in
  any frame, another site's included; a content world made from `_WKContentWorldConfiguration`
  with `allowAccessToClosedShadowRoots` (Safari's autofill uses the same) sees inside closed
  roots. Measured: that world found the frame (192, 304, 300 × 65) where the page's world found
  none; inside the frame it listed the checkbox "Verify you are human" at (93, 32.5); the
  frame's box plus that point gave (285, 336.5) on the page, what the page shows there was the
  frame itself, and the probe's click there passed the challenge. Through the app's own code
  (`LockedBrowser`, a one-off test run on this Mac at 2026-11-30 00:11 UTC): the first reading
  listed the frame's links, the next one 2 s later `f1e4 field:checkbox Verify you are human (in
  a frame of challenges.cloudflare.com)`, and `click f1e4` answered with the sign-in page.

## Risks

- Three private WebKit names (`_frames:`, `_handle`, `_WKContentWorldConfiguration` with
  `_worldWithConfiguration:`). Each is looked up at run time: without the first, no frame is
  read (as before); without the last, the world is an ordinary one and controls in closed shadow
  roots stay unlisted. CI runs the regression tests on macOS 26 and 27.
- A page could try to steer a click meant for another site's frame elsewhere: the frame is found
  in its parent by its size and origin, must be what the parent shows at the point (not hidden
  or see-through), and the click is made only after WebKit's own pointer move reached that
  element in that frame at that very point (a listener of Latchkey's world, first on the window,
  that the page can't reach); the frame's place is checked again with the pointer there, and the
  frame must have taken the press. A review found the page could otherwise put a cover over the
  frame as the pointer leaves it for the frame; that case is a test now.
- A site's check may watch its own markup: nothing is written into another site's frame
  (references live in Latchkey's world).

## Sources

- Cloudflare, Challenges: Private Access Tokens,
  https://developers.cloudflare.com/cloudflare-challenges/reference/private-access-tokens/ (a PAT
  "does not automatically solve a Challenge"; without one the visitor goes on to the challenge page).
- Cloudflare, Turnstile: challenge solve issues,
  https://developers.cloudflare.com/turnstile/troubleshooting/challenge-solve-issues/ (in a native
  app's web view: JavaScript, storage and cookies, the challenge domain reachable, a user agent
  that doesn't change during the session; all hold here).
- WebKit, "[Site Isolation] Remove _convertPoint toMainFrameCoordinates SPI",
  https://github.com/WebKit/WebKit/pull/74986; "Remove `convertRectToMainFrameCoordinates` and the
  `_convertRect:fromFrame:toMainFrameCoordinates:` SPI", https://github.com/WebKit/WebKit/pull/76620.
- WebKit's `WKWebViewPrivate.h`,
  https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebViewPrivate.h.
