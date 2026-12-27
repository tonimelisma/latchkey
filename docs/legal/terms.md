> **DRAFT, not in effect until the owner approves.** This is a proposal for the hosted relay's
> terms of service, for the owner to review. Nothing here binds anyone until the owner approves
> it, the placeholders in square brackets are filled, and the relay serves it
> ([ADR 0230](../adr/0230-the-hosted-relays-legal-texts-are-drafts-in-the-repository.md)).
> The reviewer notes at the end are not part of the published text.

# Terms of Service

Effective [EFFECTIVE DATE]

These terms are an agreement between you and [OPERATOR LEGAL NAME] ("we", "us"), who runs this
Latchkey relay. By creating an account or using this relay, you agree to them. If you don't
agree, don't use this relay.

## What this service is

Latchkey lets an AI service that you choose ("your AI service") use your own Mac, and your own Linux
servers, from wherever you use that service. It has two parts: the Latchkey app on your machine, and a
relay that passes requests between your AI service and that app. These terms cover this relay: the
website you are reading and the service behind it. It is offered free of charge.

Your AI service is operated by its own company, under that company's own terms and privacy policy. We
are not that company, and this service is not made or endorsed by it or by Apple.

## Who may use it

- You must be at least 18 years old.
- You may connect only your own machines. Don't connect a Mac or a server that belongs to
  someone else, such as an employer, unless they have clearly allowed it.
- An account is for one person. Don't share it.

## Your responsibilities

- **You choose what your AI service may do.** In the Latchkey app you turn each ability on or off, for
  example reading files, sending messages, or running commands. Turn on only what you are
  comfortable with. Your AI service can make mistakes and can be misled by what it reads, so check what
  it does.
- **You are responsible for what is done through your account,** including what your AI service does on
  your machines because you allowed it.
- **Keep your passkey safe,** and the devices it is on. Anyone who can sign in as you can give an
  app access to your machines. Tell us at once if you think someone else got into your account.
- Keep your email address working. We use it for sign-in codes, account recovery, and notices
  about your account.

## Acceptable use

You must not:

- use this relay to reach a machine or an account that isn't yours;
- attack, probe, or overload this relay, or get in the way of other people using it;
- use it for anything unlawful, or to harm or harass anyone;
- try to get around its limits or protections, such as rate limits, sign-in checks, or a
  suspension;
- send it bulk or automated traffic that has nothing to do with using your AI service with your own
  machines.

How to report abuse, and what we do about it, is in our [abuse policy](abuse.md).

## Suspension and ending

You can stop at any time. Delete account, on your account page, removes your account and what
this relay stores about you, as the [Privacy Policy](privacy.md) describes.

We may suspend or remove an account that breaks these terms or that puts this relay or other
people at risk, and we may block an email address from signing up again. While an account is
suspended, you can't sign in, your AI service's access is removed, and your machines are disconnected
from this relay; nothing on your machines is changed, and nothing the relay stores is deleted.
If you try to sign in, the relay tells you the account is suspended and how to reach us. If you
think we got it wrong, write to us.

We may also change, limit, or end this service. Where practical, we will give notice first, by
email or on this site.

## No warranty

This relay is provided "as is" and "as available", free of charge, without warranties of any
kind, express or implied, including the implied warranties of merchantability, fitness for a
particular purpose, and non-infringement. We don't promise that it will be available,
uninterrupted, secure, or free of errors, or that what your AI service does through it will be correct.
It may be unavailable, it may lose what it stores, and it may end.

## Limit of liability

To the fullest extent the law allows, we are not liable for indirect, incidental, special,
consequential, or punitive damages, or for lost data, lost profits, or harm to your machines,
your files, or your accounts, that come from your use of this relay or from what your AI service does
through it. Our total liability for any claim about this relay is limited to what you paid us to
use it in the twelve months before the claim. The service is free, so that is normally nothing.

Some places don't allow some of these limits. Where that is so, they apply only as far as the
law allows, and nothing in these terms limits liability that by law can't be limited.

## The software

The Latchkey software, the Mac app, the Linux program and the relay, is open source under the
Apache License 2.0. That licence covers the software. These terms cover your use of this relay
as a hosted service. You are free to run your own relay instead.

## Governing law

These terms are governed by the laws of [JURISDICTION], apart from its rules on conflicts of
law. If you use this relay as a consumer, you keep every protection that the law of the place
where you live says can't be given up.

## Changes

We may change these terms. When we do, we will change the date at the top, and we will tell you
about changes that matter, by email or on this site, before they take effect. If you keep using
this relay after a change takes effect, you accept the new terms.

## Contact

Questions, security reports, and reports of abuse: [CONTACT EMAIL].

---

## Reviewer notes (not part of the published text)

### Placeholders

| Placeholder | Where it goes when approved | Notes |
|---|---|---|
| `[OPERATOR LEGAL NAME]` | the relay's `OPERATOR_NAME` setting | The legal person or company that runs the hosted relay. Required, with the contact, before the relay publishes any legal page ([FR-193](../requirements/core.md)). |
| `[CONTACT EMAIL]` | `OPERATOR_CONTACT` | One plain email address; the relay refuses anything else. It is the one address for questions, privacy requests, security and abuse ([FR-193](../requirements/core.md)). |
| `[JURISDICTION]` | `OPERATOR_LAW`, e.g. a state and country | Optional in the software: without it the relay leaves out the "Governing law" section. |
| `[EFFECTIVE DATE]` | `LegalEffectiveDate` in `relay/internal/account/legal.go` | Changes whenever the text of either document changes. |

### Each statement and what backs it

| Statement | Backed by |
|---|---|
| The terms and policy are published only once a name and contact are set, and the sign-in page says "By continuing, you agree…" | [FR-193](../requirements/core.md), [ADR 0014](../adr/0014-terms-and-privacy-policy-from-the-operators-settings.md) |
| Your own Mac or Linux server | [requirements/multi-host.md](../requirements/multi-host.md) (spec 010) |
| You choose what your AI service may do; off means your AI service can't use it | Constitution III ([ADR 0001](../adr/0001-constitution.md)), FR-060, FR-061 |
| Passkeys, emailed sign-in and recovery codes, notices by email | [ADR 0006](../adr/0006-owner-authentication-passkeys-only-email-recovery.md), FR-042, FR-192 |
| Rate limits, sign-in checks | FR-042, FR-042a; in-memory abuse counters ([data-model.md](../design/data-model.md), "In memory only") |
| Delete account removes what the relay stores | FR-045, FR-687 |
| Suspension: no sign-in, your AI service's access removed, machines disconnected, nothing on them changed, nothing deleted; the refusal names the contact | FR-195, FR-196, FR-198, FR-204; `account suspend` in [self-hosting.md](../self-hosting.md), "For operators: dealing with abuse" |
| Blocking an address from signing up again | FR-197 |
| Apache License 2.0 | `LICENSE` at the repository's root |

### Differences from the text the relay serves today

The relay already serves terms from `relay/internal/account/templates/terms.html` once
`OPERATOR_NAME` and `OPERATOR_CONTACT` are set. This draft is that text with these changes,
which go into the template (and `LegalEffectiveDate`) when the owner approves:

- Linux servers are named beside the Mac (the template still says only "your Mac", though the
  relay connects Linux servers too).
- "Suspension" adds the address block, that nothing stored is deleted, and that the refusal says
  how to reach the operator, all of which the code already does.
- A link to the abuse policy. The relay has no `/abuse` page today: serving one is a code change
  (a template, a route, a footer link, and a test like those in
  `relay/internal/account/legal_test.go`), to be made once the owner approves the text.
- The Governing law section is shown as always present, since the hosted relay will set it.

### Decisions only the owner can make

- The minimum age (18 today), and whether any country is excluded.
- Whether the liability and warranty wording is acceptable in `[JURISDICTION]`; it was written in
  plain language, not by a lawyer.
- Whether the hosted relay should promise notice before it ends, and how long.
