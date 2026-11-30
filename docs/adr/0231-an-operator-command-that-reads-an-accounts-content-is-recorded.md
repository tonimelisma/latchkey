# 0231. An operator command that reads an account's content needs a reason and is recorded

- Status: accepted
- Date: 2026-11-30

## Context and problem

`relay trace export <email>` decrypts and writes out every tool call of an account, arguments and
answers included (FR-683, FR-685). The operator log (FR-195,
[ADR 0015](0015-operator-commands-in-the-relay-binary-the-running-relay.md)) recorded only the
commands that changed an account, so reading a person's content left no trace, and the export
took no reason (issue #59, found while drafting the privacy policy in
[ADR 0230](0230-the-hosted-relays-legal-texts-are-drafts-in-the-repository.md)).

## Decision drivers

- Reading someone's content is the most sensitive thing the operator can do; it should be at
  least as accountable as suspending them.
- One record of what the operator did, with one retention (FR-199), that the privacy policy can
  describe in one place.
- A record that can't be skipped: an export that fails half-way, or is interrupted, must still
  have been recorded.

## Considered options

### Required reason as the trailing words, recorded in `operator_log` before the first line (chosen)

`relay trace export <email> <reason…> [--from YYYY-MM-DD] [--to YYYY-MM-DD]`: the words after
the address are the reason, as with `account suspend` and `block`, but required. Before any line
is written, one `operator_log` row with action `trace-export`, the actor, the time, the address,
the account's IDs and, in `detail`, the reason and the days asked for. If that row can't be
written, nothing is exported.

- Good: same shape and table as the changing commands; the record exists even if the export
  then fails; no schema change.
- Bad: the running relay's operator watch reads these rows too; it ignores actions it doesn't
  act on, so they cost one row read each.

### A `--reason` flag

- Bad: a second way to give a reason, unlike the other commands.

### A separate table for reads

- Bad: two records of what the operator did, with two retentions to keep in step and two places
  for the privacy policy to name.

### Record after the export succeeds

- Bad: an interrupted export, or one that wrote most of its lines and then failed, would leave no
  record of what was read.

## Decision

The first option. FR-195a states it for every operator command that reads an account's content;
`relay trace export` is the only such command today, and a new one follows the same rule. The
served privacy policy and the drafts in `docs/legal/` say that exports are recorded and need a
reason.

## Consequences

- Scripts that call `relay trace export <email>` without a reason fail with the usage text and
  export nothing; they must add one.
- `operator_log` holds reads as well as changes; `docs/design/data-model.md` says so.
- The privacy policy's text changed, so `LegalEffectiveDate` changed.

## Confirmation

`TestTraceExportIsRecorded` (`relay/internal/operator/operator_test.go`, FR-195a): no reason, no
export and no record; with a reason, the row's actor, action, time, address, account and detail.
`TestPrivacyPolicyCoversWhatItMust` checks the served policy says exports are recorded.
