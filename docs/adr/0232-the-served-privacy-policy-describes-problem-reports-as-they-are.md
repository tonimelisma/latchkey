# 0232. The served privacy policy describes problem reports as they are, ahead of the legal review

- Status: accepted
- Date: 2026-11-30

## Context and problem

[ADR 0230](0230-the-hosted-relays-legal-texts-are-drafts-in-the-repository.md) keeps the served
terms and privacy templates as they are until the owner approves the drafts in `docs/legal/`.
But the served privacy template's problem-report paragraph had fallen behind the code: since
spec 014's D7 and D8 a report also holds the chat's tool calls with arguments and answers, the
relay's log lines, each machine's log and its record of the calls, and on a Mac each page's
record (FR-1441 to FR-1449), and the intake keeps it until the developer has dealt with it
(FR-1424). A policy that understates what is collected is wrong today, on every relay that
serves it, not only after launch (issue #60).

## Decision drivers

- The served text must match what the code does now (FR-194).
- The full legal review (ADR 0230) replaces the whole text later; a factual fix must not wait
  for it, nor pre-empt the owner's other choices.

## Considered options

### Fix only the report paragraph now, from the draft's reviewed wording (chosen)

- Good: the served policy is accurate today; the wording is the one already checked against the
  code in `docs/legal/privacy.md`; nothing the owner still has to decide (names, placeholders,
  promises) goes into the template.
- Bad: the template changes once now and again at approval, so `LegalEffectiveDate` moves twice.

### Wait for the full review

- Bad: every relay keeps serving a policy that understates what a report holds.

### Serve the whole draft now

- Bad: serves text the owner hasn't approved, with placeholders (ADR 0230).

## Decision

The served template's problem-report item says what a report holds, how it is blanked and
labelled, how long the relay and the intake keep it, and the in-memory log lines kept to build
one, in the draft's wording with "Latchkey's developer" for the draft's `[DEVELOPER NAME]`.
FR-1454a requires it. `LegalEffectiveDate` changes with it. Nothing else in the template
changes for this.

## Consequences

- The draft's "Differences from the text the relay serves today" no longer lists the report
  paragraph.
- A later change to what a report holds changes this paragraph in the same PR (the test below
  fails otherwise for what it checks).

## Confirmation

`TestPrivacyPolicyDescribesProblemReports` (`relay/internal/account/legal_test.go`, FR-1454a).
