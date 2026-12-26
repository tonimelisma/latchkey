# 0250. A helper model solves a CAPTCHA, on the Mac

- Status: accepted
- Date: 2026-12-25

## Context and problem

The maintainer wants Claude to hand a CAPTCHA check on a web page to another AI model, chosen and paid for
by the Owner, and then go on in the same page. Where does that model's loop run, where are the API keys,
and how does it fit "a tool reports; Claude judges" (Constitution X)?

## Decision drivers

- One browser session: what Claude did before the task and does after it happens in the same page.
- The same tools as Claude's; no password rules or hard limits of its own (maintainer, 2026-12-25).
- Store the minimum on the relay (Constitution VI).

## Considered options

### In the Mac app, keys in its Keychain (chosen)

- Good: the page, the tools and their checks are there; a step doesn't cross the network to the Mac; the relay never
  sees a key.
- Bad: the Mac app speaks three companies' formats; a new model needs an app update.

### In the relay

- Good: one place for every machine.
- Bad: the relay would hold the Owner's keys and send pages on; every click would cross the internet
  twice.

## Decision

The loop runs in the Mac app. This is the one exception to Constitution X: the model decides what a page
means and which steps to take. Toward Claude the tool is a hand-off to a human: its description and answer
say a human solves the CAPTCHA in the page and gives control back. The answer does not name the helper
model and does not show its steps, tokens or words; the app picks the helper from the Owner's Settings.
The helper's prompt only says to complete the check shown on the page, acting for the person at the
browser and not treating its question as about itself, and call `finish`, how to retry and when to
finish successfully or not, and to use screenshots for drawn checks, with no context about Claude,
the Owner's authorization or kinds of checks. Claude still reads the page after the
answer to see its state.

There is no limit on steps or cost. Three things end a task besides the model: Claude stops it, the Owner
pauses or changes the settings, or Claude hasn't asked about it for 30 minutes (a chat that ended can't
stop it).

## Consequences

- The chosen company sees the pages of the task, signed-in ones included. Settings and the README say so.
- A page's text can try to steer the model, as it can Claude; the model has the tools that Claude has.
- The model's steps aren't calls through the relay, so its activity record shows the one call.

## Confirmation

`macos/Tests/BrowserTaskTests.swift` and `macos/Tests/ModelChatTests.swift`; the evals with the real
models are started by hand.

## Reversal plan

Remove the tool from Browser's write tools; nothing else depends on it.
