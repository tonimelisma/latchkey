# 0277. What was typed stays while the page works

- Status: accepted
- Date: 2026-12-28

## Decision

After `logins_fill` presses the button, Latchkey empties the password or code once the page has settled, as before
([ADR 0150](0150-typing-into-a-page.md)), but not while the page keeps that button turned off and the field still holds
something. It waits at most 15 seconds, and never past the time the call needs to empty the field and answer.
If the button is off even then, the field is emptied all the same, and the answer says that the page may not have read it.

## Why

Problem report 2026-12-28: a site asks its server for a token first, works for some seconds, and only then reads the password.
Latchkey had emptied the field by then. The site sent the sign-in without a password and showed "unknown error", so nobody could tell why.

## Alternatives

- A fixed longer wait for every site: slower everywhere, and still a guess.
- Waiting until a request holds the password: many sites encrypt or hash it, so it would never be seen.
- Emptying only at the next call: the password would stay in the page for as long as the AI doesn't come back.
- Telling the page that the field was emptied, with an input event: the site would then refuse the empty field, not sign in.

## Consequences

A password or code can stay in its own site's page for up to 15 seconds more. No answer shows it meanwhile (FR-1311, FR-1725), and no
other call acts in the page; one in another window of the same site still could, as before. A page that keeps the button off for another reason makes the answer that much later. A page that reads the
field late without turning its button off still finds nothing.
