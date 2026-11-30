# 0222. A saved sign-in in a frame of its own site

- Status: accepted
- Date: 2026-11-29

## Context and problem

Issue #22: a page of a site can sign in through a frame of a sibling subdomain (login.example.com
in www.example.com). That frame is another origin, so Latchkey's own browser lists its fields as
frame references (`f1e3`, ADR 0211) and logins_fill refused them. Spec 013's rule (DL-316, ADR
0195) keeps a saved sign-in out of another *site's* frame; a frame of the same site is allowed by
it. The sign-in checks (FR-1372, FR-1377) ran in the page's main frame only. Requirement: FR-1379.

## Decision drivers

- A secret goes only into a field of the checked kind on the saved site (`.claude/rules/secrets-and-pages.md` 2).
- Decide from what WebKit knows (origins, frame ids, its own address), never the page's word (rule 1).
- Reuse the page path's checks unchanged, so the frame isn't checked less.

## Considered options

### The page path's scripts run in the frame, behind a frame rule decided from WebKit's origins (chosen)

- Good: `fillPlan`, `fillFocus`, `fillHeld`, `fillPaste`, `markField` and `clearSignIn` are the
  same scripts, run in the frame with its host; the frame rule (`PageScripts.fillHost(_:frames:)`)
  takes the origins of the frame, every frame around it and the page from WebKit's frame tree.
- Bad: the field's reference is written on it (`data-latchkey`) in the frame, as on the page:
  acceptable, the frame is the saved site's own; tests can't run https (no local https server),
  so they give the rule's answer as http in a debug build.
- Failure modes: a frame that doesn't answer stops the typing (bounded); a frame that doesn't
  confirm it was emptied makes the answer say so.

### Separate frame versions of the sign-in scripts in the frames world

- Bad: a second copy of the field checks to keep equal to the first.

### Keep refusing

- Bad: sites whose sign-in is in such a frame can't be signed in to in Latchkey's own browser.

## Decision

`LockedBrowser.fillReal` hands a frame reference to `fillRealInFrame`: the chain of origins from the
frame up to the page goes to `framesHost` (production: `PageScripts.fillHost(login, frames:)`,
https only, each origin one the sign-in fills on; a release build accepts only "https:" in any
case, `secureScheme`); `othersite` otherwise. `OtherFrames.nameField` writes the reference on the
field (refused when another element already carries it); the sign-in scripts run in the frame with
its scheme and host; each field is taken into the frames world (`OtherFrames.adopt`, which needs
this fill's token too) and gets the verified click (`clickFrameElement`); before every character
the page's address must be unchanged and the frame must say in Latchkey's world that WebKit gives it the page's focus (`OtherFrames.hasPageFocus`); after it,
`RealInput.lastTarget` must say the character went into the marked field on the frame's host. The
frames typed into are kept with their host and emptied by `clearSignIn`, which throws when one
still there doesn't confirm (the fill's shielded `clear()`, ADR 0214, then says it couldn't empty
the field). A press may name a frame's button (`hasFrameControl`).

Security review 2026-11-29 (all fixed): the chain left out the page, so a page that went to another
site after the call read its address could have the password typed into the site's frame inside it
(`aFrameOfTheSiteInAPageOfAnotherSiteGetsNothing`); the clean-up's frame failures were silent; the
20 s didn't cover each field's set-up; a decoy with the same reference could be taken; the scheme
seam is now debug-only.

## Consequences

- Sibling-subdomain sign-in frames work in Latchkey's own browser; Claude's Safari tabs still fill
  only the page itself.

## Confirmation

`macos/Tests/RegressionFrameSignInTests.swift` (FR-1379): the rule on its own; a password typed key
by key into a frame of localhost in a page at 127.0.0.1 and emptied with the page; a password never
into the frame's text field; another site's frame refused by the rule; the page taking the focus
after one character; a site frame in another site's page refused; the frame's script refusing a
scheme other than Latchkey's.

## Retirement proof

Spec 013 DL-316 changes, or ADR 0211 is retired.

## Reversal plan

Route frame references in `fillReal` back to a refusal; `fillRealInFrame`, `clearSignIn`'s frame
part and the `scheme` parameter go with it.
