# 0248. The Mac sends its sign-ins to the browser container

- Status: accepted; the browser is in the Linux program since [ADR 0252](0252-the-browser-runs-in-the-linux-program.md), so read "a Linux server with its browser on" for "browser container"
- Date: 2026-12-25

## Context and problem

The browser container is for when the Mac is off, and most of what is worth doing on the web is behind
a sign-in. The Mac app already holds the owner's passwords and code generators, taken from Apple's
Passwords.

## Decision drivers

- Signing in must work with the Mac off (maintainer, 2026-12-25).
- No copying of files by hand, and nothing to do on the Mac for a new container.
- Smallest scope: no encryption, no choosing of sign-ins, no passkeys, no fallbacks (maintainer,
  2026-12-25).

## Considered options

### The Mac sends the whole list through the relay, in advance (chosen)

- Good: uses the connection both machines have; an export updates the container; a new one is filled by
  itself.
- Bad: the passwords pass through the relay's memory, and lie readable in the container beside a
  browser that opens any page.
- Failure modes: whoever controls the relay, the computer the container runs on, or a page that breaks out
  of Chromium's sandbox can read them.

### The Mac types each password when it is needed

- Good: nothing is stored in the container.
- Bad: doesn't work with the Mac off, which is the point.

### Encrypting the list, with the key beside it

- Good: the relay couldn't read the list if it were encrypted for the container.
- Bad: the container must decrypt it by itself, so its key lies beside it; rejected as more than the
  scope asks.

## Decision

Two messages, `logins_wanted` and `logins`, sent only between a Mac and browser containers of one account.
Which machine is a browser container is settled when the owner approves its pairing, on a page that says
every password will be sent there; a server that later only claims the feature gets nothing. The relay
stores and logs nothing of the lists. The container keeps the newest list in a plain file.

## Consequences

- FR-1310 of Sign-in no longer says that the copies stay on the Mac.
- An owner without a browser container sees no change: their Mac is never asked.
- Someone who runs a relay for others could read the passwords of those who add such a container.
  The privacy policy and `docs/how-it-works.md` say what is sent.

## Confirmation

`relay/internal/hub/logins_test.go`, `linux/internal/browser/logins_test.go`, and
`go run ./cmd/e2e browser`.

## Retirement proof

The two message types are gone from `relay/agentproto`.

## Reversal plan

Remove the feature from the Mac's hello: the relay then never asks. Removing the sign-ins on the Mac
first empties the containers.
