# 0217. A check that the person is human is left to the person

- Status: superseded by [ADR 0244](0244-a-human-checks-controls-work-like-any-others.md). The
  maintainer never made this decision: the coding agent that wrote it did
- Date: 2026-11-29
- Supersedes in part: [ADR 0211](0211-other-sites-frames-in-latchkeys-own-browser.md) (a check's
  widget in another site's frame is listed, but no longer clicked)

## Context and problem

Issues #26 and #27: at sign-in, eBay showed a check page and Amazon a check box (before the form,
or after the code) that Latchkey's browser "didn't get past", in both browsers, cause not found.
Both are the sites asking whoever is at the browser to show they are a person: a CAPTCHA, a
"verify you are human" step, a challenge page in front of the site. Claude was told nothing about
it: the answer was the page as any other, Claude clicked at it or waited, and the sign-in stalled
without a word of why.

Such a step exists to tell a person from a program. Latchkey drives a browser for Claude; doing
the step for Claude, or getting around it, would be defeating the site's own control, which
Latchkey doesn't build (decided 2026-11-29 for issues #26 and #27 by the coding agent, not the maintainer: recognize the step and say so,
build nothing that solves or evades it). What the person needs is to be told plainly, so they can do it themselves.

Requirements: FR-499, FR-499a ([requirements/browser.md](../requirements/browser.md)); Constitution
II (never hang) and X (a tool reports).

## Decision drivers

- Never solve, skip or evade a check that a person is human: no clicking its box, typing its
  characters, holding its button for Claude, and nothing that hides Latchkey from the site.
- Fail plainly, never silently: Claude must learn why the page doesn't move on and what to ask
  of the person.
- A tool reports (Constitution X): say what the page shows, in Latchkey's own words, and leave
  the rest of the page as it is; no waiting, no retrying.
- Few false alarms: reCAPTCHA's invisible badge and Turnstile's invisible mode sit on many
  ordinary sign-in pages and ask nothing of anyone; an article about CAPTCHAs isn't one.

## Considered options

### Recognize the check from what the page shows, say so at the top of the answer, and refuse actions inside a check's widget (chosen)

- What is read: the addresses of the frames that show (at least 30 × 30 points), from the page's
  own reading and, in Latchkey's own browser, from WebKit's frame tree (frames in closed shadow
  roots too); matched against the widgets' known hosts and paths (reCAPTCHA's anchor and
  challenge frames but not `size=invisible`, Cloudflare's challenge platform, hCaptcha, Arkose
  Labs, DataDome, GeeTest, AWS WAF). Elements only such checks have (a press-and-hold box, a
  CAPTCHA picture or field, Amazon's `validateCaptcha` form). On a short page (at most 3,000
  characters) only, the title and text: "verify you are human", "pardon our interruption",
  "enter the characters you see", "checking your browser before", and the like.
- What Claude is told, before the page's own content: the page asks the person to show they are
  human (naming the check), Latchkey doesn't do that step for anyone, and unless the page goes on
  by itself Claude should tell the person to do it themselves in their own browser and carry on
  once they have. Addresses are matched with the host's final dot dropped and the path decoded and
  resolved, and reCAPTCHA counts as invisible only when every `size` of its address says so.
- A click or hover on a control inside such a widget's frame (or a frame inside one) does
  nothing and says the same.
- Good: plain, immediate, no new tool argument; works in both browsers; the rest of the page
  (a sign-in form beside a widget) stays usable.
- Bad: a list of known widgets and phrases to keep; a new check vendor goes unnamed until added
  (the page then reads as any other, as before).

### Leave it as it was: list the widget's controls and let Claude click them (ADR 0211)

- Bad: Latchkey's real click on a check's box is doing the person's step for them; and Claude
  was still told nothing when the check wanted more than a click.

### Stop every action on a page with a check

- Bad: invisible and badge checks are on ordinary sign-in pages; refusing the whole page would
  break sign-ins that need no person's step.

### Ask the person on the Mac's screen to do it in Latchkey's own browser

- Bad: Latchkey's own browser is off screen by design (Constitution IV), and the person may be
  away from the Mac; the person's own browser is where they can do it.

## Decision

- `HumanCheck` (`macos/App/Browser/HumanCheck.swift`) holds the widgets, the marks and the
  phrases, and names the check a page shows (`seen`), or none.
- `PageScripts.read` also answers `frames` (the addresses of the frames that show, at most 40)
  and `checks` (marks of check elements that show); `LockedBrowser.addOtherFrames` adds the
  addresses of other sites' frames that show from WebKit's frame tree. Neither goes into Claude's
  answer.
- `PageScripts.answer` puts `HumanCheck.note` after the title line, before the page's own
  content, whenever `seen` names a check (FR-499).
- `LockedBrowser.frameSpot` refuses a click or hover in a frame (or a frame inside one) whose
  address is a check's widget, with `HumanCheck.refusal`; nothing is moved or pressed (FR-499a).
  Other actions in other sites' frames were already refused (FR-498).

## Consequences

- At eBay's check page, Amazon's CAPTCHA, a Cloudflare or reCAPTCHA box, Claude reads at once
  that the person has to do this step in their own browser, and says so to them.
- Cloudflare's "Verify you are human" in Latchkey's own browser is no longer clicked by
  Latchkey (ADR 0211's reason for reading other sites' frames); other sites' frames still are
  (an embedded button, a payment form's buttons).
- A widget that passes by itself (Turnstile's managed mode) still shows: the note says to ask
  the person only when the page doesn't go on by itself.
- What remains (security review 2026-11-29): a widget in a frame of the page's own site (Google's
  own "unusual traffic" page) is named, but its controls are read by the page's own reading, with
  ordinary references, and a click on them isn't refused; a widget with no address of its own
  (loaded into an empty frame by script) isn't recognized by its frame.
- Sign-in on such a site goes through the person: once they have done the step in Safari, Claude
  can carry on in their tab (FR-424).

## Confirmation

`macos/Tests/HumanCheckTests.swift`: a Cloudflare-like widget frame in a closed shadow root and a
reCAPTCHA-like checkbox frame are named and their box isn't clicked; reCAPTCHA's invisible badge
isn't counted; a challenge page like eBay's and a picture CAPTCHA like Amazon's are named; a long
article about CAPTCHAs and a plain sign-in page aren't.

## Retirement proof

Sites stop asking people to show they are human, or a standard lets a browser say the person
already has (a private access token Latchkey's own browser could present as Safari does).

## Reversal plan

Remove `HumanCheck`, the `frames` and `checks` fields of the page reading, the note in
`PageScripts.answer` and the refusal in `frameSpot`.
