# 0230. The hosted relay's legal texts are drafts in the repository until the owner approves them

- Status: accepted
- Date: 2026-11-30

## Context and problem

The hosted relay can't launch without terms of service, a privacy policy and a way to handle
abuse (issue #5, "a launch blocker"). The software already serves terms and a privacy policy
from templates once `OPERATOR_NAME` and `OPERATOR_CONTACT` are set
([ADR 0014](0014-terms-and-privacy-policy-from-the-operators-settings.md), FR-193, FR-194), and
the operator's abuse commands exist (FR-195 to FR-199,
[ADR 0015](0015-operator-commands-in-the-relay-binary-the-running-relay.md)). What is missing is
text only the owner can approve: who the operator legally is, the governing law, the contact
address, response times, and some product choices (when the operator reads tool-call content,
whether a suspended person is emailed). The templates have also fallen behind the code in one
place: they understate what a problem report holds since spec 014's D7 and D8.

## Decision drivers

- Every statement must match what the code does, and be checkable against a requirement.
- Nothing about the operator is written into the software (FR-194); the public repository holds
  no personal details of the owner.
- Nothing is published, served or linked before the owner approves it.

## Considered options

### Drafts in `docs/legal/`, with reviewer notes (chosen)

- Good: reviewable as a pull request beside the code they describe; each draft ends with notes
  that tie each data item and promise to a requirement or ADR, and list the placeholders and
  open decisions. The served templates stay as they are until approval.
- Bad: for a while the drafts and the templates both hold the text.
- Failure modes: a draft read as if it were in effect; each starts with a banner saying it is
  not.

### Edit the served templates directly

- Bad: the hosted relay would serve unapproved text as soon as the operator settings are set,
  and the placeholders can't be expressed as settings that don't exist yet.

### Keep the texts outside the repository

- Bad: they couldn't be checked against the code, and a self-hoster would never see them.

## Decision

`docs/legal/terms.md`, `docs/legal/privacy.md` and `docs/legal/abuse.md` hold the hosted relay's
proposed texts, each starting with "DRAFT, not in effect until the owner approves", with the
operator's legal name, jurisdiction, contact and the other choices left as bracketed
placeholders, and reviewer notes that are not part of the published text.

Before launch, in this order:

1. The owner reviews the three drafts and decides every placeholder and open decision they list.
2. The hosted relay's settings get `OPERATOR_NAME` (the legal name), `OPERATOR_CONTACT`,
   `OPERATOR_LAW` (the jurisdiction), `OPERATOR_PROVIDERS` and `BACKUP_DAYS`, in its private
   operations repository, never in this one.
3. In one PR: the approved text goes into `relay/internal/account/templates/terms.html` and
   `privacy.html` with a new `LegalEffectiveDate`; the abuse policy is served (a page linked
   beside Terms and Privacy, or folded into the terms, as the owner decides), with tests like
   those in `relay/internal/account/legal_test.go`; and the drafts are deleted, so the templates
   are again the one owner of the text.
4. Linked where people agree: once the settings are set, every relay page's footer (the landing
   page included), the sign-in step and the authorization-server metadata already link the terms
   and policy (FR-193), and the abuse policy joins them. The Mac app's setup and the Linux
   program's pairing don't link them yet: each gets a requirement and a test.

## Consequences

- Until step 3, the relay serves the existing templates wherever the operator settings are set;
  the hosted relay doesn't set them before launch.
- Any change to what the relay stores updates `docs/design/data-model.md`, the template and, while
  they exist, the drafts' reviewer notes.

## Confirmation

Review rule: a change to `docs/legal/` names, in its reviewer notes, the requirement or ADR
behind each data item and promise. The served text stays checked by
`relay/internal/account/legal_test.go` (FR-193, FR-194).

## Retirement proof

The drafts are retired by step 3: the approved text is served, and `docs/legal/` is gone.

## Reversal plan

Delete `docs/legal/` and supersede this ADR with one saying where the texts are reviewed
instead; nothing in the code depends on them.
