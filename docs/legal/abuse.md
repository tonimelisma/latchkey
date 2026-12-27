> **DRAFT, not in effect until the owner approves.** This is a proposal for the hosted relay's
> abuse policy, for the owner to review. Nothing here binds anyone until the owner approves it,
> the placeholders in square brackets are filled, and the relay serves it
> ([ADR 0230](../adr/0230-the-hosted-relays-legal-texts-are-drafts-in-the-repository.md)).
> The reviewer notes at the end are not part of the published text.

# Abuse policy

Effective [EFFECTIVE DATE]

This page says how to tell us that this Latchkey relay is being misused, what we can and can't
see when we look into it, and what we can do about it. This relay is run by
[OPERATOR LEGAL NAME] ("we", "us"). What counts as misuse is in the
[Terms of Service](terms.md), under "Acceptable use".

## How to report abuse

Write to [CONTACT EMAIL]. Please include:

- what happened, and when (with your time zone);
- the email address of the account, if you know it, or anything else that identifies it, such
  as a message, file, or web request that came from it;
- how it affects you or others.

If you found a security weakness in Latchkey itself rather than misuse of this relay, please
report it privately as the project's [security policy](../../SECURITY.md) says, not here.

We will confirm that we received your report within [ACKNOWLEDGEMENT TIME]. We aim to act on a
report of harm in progress (someone reaching a machine or account that isn't theirs, or an
attack on this relay) within [URGENT ACTION TIME], and on other reports within
[ACTION TIME]. If the law requires us to act faster, we do.

## What we can see

Latchkey connects an AI service that a person chose to their own Mac or Linux server through this
relay. When we look into a report, we can see what the relay stores, which our [Privacy
Policy](privacy.md) lists in full. In short:

- **The account**: its email address, when it was created and last signed in, whether it is
  suspended, whether a machine is connected, and how many AI apps have access.
- **Its machines and AI apps**: each machine's name, kind, versions and latest state, and
  each AI app the person approved.
- **What happened**: the activity log (which tool ran, when, from which AI app, and how it
  went) and the record of events on the account (connections, sign-in attempts, approvals,
  refused requests).
- **The content of tool calls.** The relay keeps the full content of every tool call made
  through it, what the AI service asked and what the machine answered, encrypted with a key that we
  hold. We can read it. Reading it takes a command that needs a reason, and we record each time
  we do, as below.
- **The web server's access log**, for 30 days: network addresses and the web addresses
  requested.

## What we can't see

- Anything on a person's machines that the AI service was not asked to do through this relay. Their
  machines only connect outward to the relay; we can't reach into them.
- Their conversations with their AI service. Those are between them and that service.
- Problem reports a person chose to share: they are encrypted so that only Latchkey's developer
  can read them, and the relay can't.
- Passwords (there are none), the private part of passkeys, and machines' private keys.
- Anything after an account is deleted, except a blocked address and our record of what we did.

## What we do

Depending on what we find, we can:

- **Suspend the account.** The person is signed out everywhere, every AI app loses its
  access, and their machines are disconnected from this relay and can't reconnect. This takes
  effect at once, and within seconds for connections already open. Nothing is deleted and
  nothing on their machines is changed. When they try to sign in, they are told that the account
  is suspended and how to reach us; the Latchkey app on their Mac says the same.
- **Block an email address,** so it can't sign up or sign in again. An account with that address
  is suspended too.
- **Delete the account,** with the same effect as the person's own Delete account: everything
  the relay stores about it is removed.
- **Lift a suspension or a block,** if we got it wrong. The person then signs in again and has to
  approve their AI apps again.

We record every one of these actions, and every time we read an account's tool-call content,
with the reason we gave, who did it and when, and keep that record for one year.

We don't change anything on anyone's machines, and we don't read, copy or keep anything from
them beyond what the relay already stores.

## Telling the person, and appeals

[NOTICE POLICY: whether, and when, we email the person that their account was suspended or
deleted, and with what reason.] A suspended person can write to [CONTACT EMAIL] to ask why, or to
ask us to lift the suspension. We will answer within [APPEAL RESPONSE TIME].

## Requests from authorities

[LAW ENFORCEMENT POLICY: what we require before disclosing what the relay stores (for example a
valid legal order from [JURISDICTION]), and whether we tell the person unless the law forbids
it.]

## Contact

Reports of abuse, and questions about this policy: [CONTACT EMAIL].

---

## Reviewer notes (not part of the published text)

### Placeholders

| Placeholder | What the owner decides |
|---|---|
| `[OPERATOR LEGAL NAME]`, `[CONTACT EMAIL]`, `[JURISDICTION]`, `[EFFECTIVE DATE]` | As in the terms and the privacy policy; the relay has one contact address (`OPERATOR_CONTACT`) for everything, abuse included. |
| `[ACKNOWLEDGEMENT TIME]` | How soon a report is acknowledged (for example 2 working days). |
| `[URGENT ACTION TIME]` | How soon harm in progress is acted on (for example 24 hours). |
| `[ACTION TIME]` | How soon other reports are acted on (for example 7 days). |
| `[APPEAL RESPONSE TIME]` | How soon an appeal is answered. |
| `[NOTICE POLICY]` | Whether a suspended person gets an email. The relay sends none today: they learn of it when they sign in or from the Mac app. An email on suspension would be a code change. |
| `[LAW ENFORCEMENT POLICY]` | What is required before disclosure, and whether the person is told. |

The response times are promises a single operator has to keep; choose ones that hold during a
holiday.

### Each statement and what backs it

| Statement | Backed by |
|---|---|
| The account fields the operator sees | `account list`, FR-195; [self-hosting.md](../self-hosting.md), "For operators: dealing with abuse" |
| Activity log, event record | FR-022, FR-631, [ADR 0017](../adr/0017-relay-audit-trail.md) |
| The operator can read tool-call content | Trace files encrypted with a key derived from the relay's key file, which the operator holds, and `relay trace export <email>`: FR-683, FR-685, Constitution VI as amended 2026-11-15 ([ADR 0001](../adr/0001-constitution.md)); `relay/internal/operator/operator.go` |
| Access log, 30 days | [data-model.md](../design/data-model.md), "Not stored"; [ADR 0030](../adr/0030-the-hosted-relays-server-locked-down-and-watched.md) |
| Machines only dial out; nothing reaches into them | Constitution I, [ADR 0002](../adr/0002-nat-traversal-the-mac-app-keeps-one-outbound-websocket-to.md) |
| Problem reports are sealed to the developer; the relay can't open them | FR-1413, SC-1402. On the hosted relay the developer may also be the operator; if so, this line must say that we can read the reports we receive, and the privacy policy's `[DEVELOPER NAME]` decides it. |
| Suspend: signed out, access removed, disconnected, no reconnect, nothing deleted, Mac keeps its pairing, the refusal names the contact, the Mac app says so | FR-196, FR-204 |
| At once, and within seconds for open connections | FR-198 (within 5 seconds) |
| Block an address; its account is suspended | FR-197 |
| Delete the account like Delete account | FR-195, FR-045, FR-687 |
| Lift: sign in and approve AI apps again | FR-196; `account unsuspend` |
| Every action, and every read of tool-call content, recorded with reason, actor and time, one year | FR-195, FR-199, FR-195a, [ADR 0015](../adr/0015-operator-commands-in-the-relay-binary-the-running-relay.md) |

### Decisions only the owner can make

- **When the operator reads tool-call content.** The code lets the operator export any account's
  full activity at any time. This draft says only that we can. The owner should decide whether to
  promise more, for example "only when investigating a specific report". The recording half is
  kept by the code: the export requires a reason and is recorded in the operator's record before
  anything is exported (FR-195a, [ADR 0231](../adr/0231-an-operator-command-that-reads-an-accounts-content-is-recorded.md)).
- The placeholders above.
- Whether this page is served by the relay (a code change: a template and route like
  `/terms`), or its text is folded into the terms.
