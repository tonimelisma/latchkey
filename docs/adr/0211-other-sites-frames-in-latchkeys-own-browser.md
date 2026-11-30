# 0211. Other sites' frames in Latchkey's own browser

- Status: accepted; superseded in part by [ADR 0214](0214-a-check-that-the-person-is-human-is-left-to-the-person.md) (a check that the person is human, such as Cloudflare's, is no longer clicked)
- Date: 2026-11-29

## Context and problem

Two problem reports of 2026-11-29 (Mac app 0.8.266, Mac unlocked): a site behind Cloudflare's
managed challenge stayed on "Performing security verification" in Latchkey's own browser; in
Safari, where the owner was signed in, it worked. Measured
([research](../research/2026-11-29-cloudflare-challenge.md)): the view gives the challenge what
Safari gives it (user agent, `navigator`, screen and window, visibility, timers), and a real click
of Latchkey's own mouse on the challenge's "Verify you are human" passes it in under a second.
What failed: the checkbox is in a frame of `challenges.cloudflare.com` that the page keeps in a
closed shadow root, and in a closed shadow root again inside the frame. `PageScripts.read` reads
only frames of the page's own site, through open shadow roots, so neither the frame nor the
checkbox was listed, and Claude had nothing to click. Unclicked, the challenge reloads itself after
about two minutes; the `cf_clearance` the report saw near the close came with that reload.

Requirements: FR-496, FR-497, FR-498 ([requirements/browser.md](../requirements/browser.md)); FR-478
and FR-482 (real mouse); Constitution IV and X.

## Decision drivers

- What works for a person in Safari is Latchkey's to make work (CLAUDE.md): the person sees the
  box and ticks it.
- A tool reports; Claude judges (Constitution X): list what is there and let Claude click it; no
  step Claude didn't name, nothing that decides a page is a challenge.
- No new argument in the tools' schema without the maintainer (Working style).
- A click meant for one frame must never land in another: decided from what WebKit itself knows,
  never from what a page answers (`.claude/rules/secrets-and-pages.md` 1).
- Nothing written into another site's page (a check may watch its own markup).

## Considered options

### Read other sites' frames through WebKit's frame tree, in a world that sees closed shadow roots, and click with the real mouse at the frame's place (chosen)

- Good: no schema change: the controls come with references (`f1e3`) like the page's own, and
  `click` and `hover` take them; works for any widget in another site's frame (a check, an
  embedded button, a payment form's buttons).
- Bad: four private WebKit names (`_frames:`, `WKFrameInfo._handle` and `_isFocused`,
  `_WKContentWorldConfiguration` with `+[WKContentWorld _worldWithConfiguration:]`), each looked
  up at run time; typing in such frames isn't covered yet.

### A click at a point read off a screenshot (`x`, `y` for browser_act)

- Good: general (canvas, maps); no frame logic.
- Bad: a new schema shape (the maintainer's); Claude must think of a screenshot when the list
  shows nothing to click; Latchkey couldn't check what the point reaches.

### WebKit's accessibility tree

- Bad: in-process it is one remote group with no children; walking it needs the Accessibility API
  on Latchkey itself.

### `_convertRect:fromFrame:toMainFrameCoordinates:`

- Bad: WebKit is removing it (pull requests 74986, 76620) for giving wrong results.

## Decision

- `OtherFrames` (`macos/App/Browser/OtherFrames.swift`): a world, `latchkey-frames`, made with
  `allowAccessToClosedShadowRoots` (an ordinary world where WebKit lacks it). After the page's own
  reading, `LockedBrowser.addOtherFrames` asks WebKit for the frame tree and reads each frame the
  page's reading can't reach (one of another origin, or inside one), at most 10, 2 s each and 4 s
  in all, with `OtherFrames.list` in that world: the visible controls (as `PageScripts.read`
  lists them, secret values blanked), at most 40 per frame, and the frame's text. References are
  `f<frame>e<n>`: the frame's number in this page is kept by WebKit's lasting frame number, the
  element is kept in the world's own map (never an attribute), and a new page in the frame
  numbers on from where the last one stopped, so an old reference names nothing. Each control's
  label ends "(in a frame of <site>)" with the site from WebKit's `WKSecurityOrigin`. A frame
  smaller than 2 × 2 adds nothing (FR-496).
- A click or hover on such a reference (`LockedBrowser.frameSpot`, `pointAtFrameElement`):
  `RealInput.spot` runs in the frame (same refusals and "drawn over" note as on the page, in the
  frame's own coordinates); then, frame by frame up to the page, `OtherFrames.place` finds the
  frame in its parent (the one frame element of the frame's inside size and origin, through
  closed shadow roots), refuses it when the page hides it or makes it see-through, scrolls it into
  view, adds its box, and checks that what the parent shows at the point is the frame; the climb
  has one 10 s budget and goes at most 8 frames deep. Then the view's pointer moves there, and
  `OtherFrames.moveRecorder` (a listener of the world, first on each frame's window) must have
  seen WebKit's trusted move at the element's point within 1.5 points, onto that element
  (`OtherFrames.reached`). With the pointer there the frame's place is found again (the page sees
  the pointer pass over it and could draw over the frame as it leaves), then the press; after it,
  the frame must have taken the trusted mousedown at the element, or the answer says the press
  went to something else of the page. Each refusal goes to the browser log (FR-497; security
  review 2026-11-29). The world's globals are read only as the window's own properties, so an
  element named like one (DOM clobbering) reads as nothing.
- Every other action on such a reference (typing, keys, select, scroll, attach, a save,
  logins_fill) is refused with what does work (`OtherFrames.onlyPointer`, FR-498); no key is
  pressed while the focus is in another site's frame (`OtherFrames.focusedFrame`: WebKit's own
  `WKFrameInfo._isFocused` over the frames the page can't reach, asked before every key; where
  WebKit lacks it, the page asked in the world, failing closed), and typing doesn't start there. Typing isn't asked again per
  character (keys go without a wait between them): a page that moves the focus while Claude types
  takes the text anyway, and secrets go through logins_fill's per-character check.
- A problem report's page part says what the last reading found in other sites' frames
  (`other_frames`: site, size, controls listed, or why not) and whether the world sees closed
  shadow roots.

## Consequences

- Claude sees "Verify you are human (in a frame of challenges.cloudflare.com)" and clicks it as a
  person does; the page then loads.
- Pages with ad or embed frames list a few more controls (40 per frame at most).
- A WebKit without the private names reads no other site's frame, as before.
- What remains: a page that draws over the frame in the moment between the last check and the
  press gets that one press (it is the page Claude is on); the answer then says so. A page's own
  text can say "(in a frame of …)": only a reference that begins with f is one of another site's
  frame.

## Confirmation

`macos/Tests/RegressionOtherSiteFrameTests.swift`: a page at 127.0.0.1 with its check in a frame
of localhost in a closed shadow root, the checkbox in a closed root of its own, passing only a
trusted click (FR-496, FR-497); a page drawn over the frame gets no click (FR-497); typing there is
refused (FR-498); an old reference reaches nothing; a 1 × 1 frame adds nothing.

## Retirement proof

WebKit gives a public way to find and act on elements across frames and closed shadow roots, or
pages stop putting their checks in other sites' frames.

## Reversal plan

Remove `addOtherFrames` from `LockedBrowser.page(offset:)` and the frame branches of `click` and
`hover`; `OtherFrames.swift` and its user script go with them.
