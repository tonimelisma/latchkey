# 0191. Decision log: mail

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-10-29 to 2026-11-05 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
mail, whose current behavior is in [the mail requirements](../requirements/mail.md). Each row keeps its alias `DL-NNN`, its
position in the log, and the date it was decided; code and docs that cited "decisions.md,
<date>" find the row here by its date.

## Decision drivers

- Every decision in one place, an ADR, with nothing lost from the log.
- The behavior each decision produced is stated in the requirements; these rows say when and why.

## Considered options

### One ADR per area, the rows unchanged

- Good: nothing reworded or lost; a reader finds an area's history in one file.
- Bad: an entry is a row, not a full MADR record.
- Failure modes: none for running code; a row whose "Where" names a file that later moved still
  names its old place.

### One ADR per row

- Good: one decision per file.
- Bad: about 425 files of one sentence each, most restating a requirement.
- Failure modes: the index becomes unreadable.

## Decision

One ADR per area, the rows unchanged, in the log's order:

| Alias | Date | Decision | Where |
|---|---|---|---|
| DL-214 | 2026-10-30 | Mail sends through Mail's compose window with Accessibility, never Mail's scripted content (which arrives indented as a quote in other mail apps); with the screen off or locked, sending is refused and says why | spec 008 |
| DL-215 | 2026-10-29 | MimeFoundation decodes mail (pinned by commit) | spec 008 |
| DL-218 | 2026-10-29 | Mail (spec 008, draft for review): a separate send tool; Read & write includes sending; text search newest first within a time limit, no copy of mail kept; delete to the account's Trash; every account; move, junk, read, flag in; mailbox management, rules, mail merge out; reading leaves mail unread and Claude marks it read when the Owner sees it; starts at Read & write (supersedes Mail in the 2026-10-22 roadmap row) | spec 008 |
| DL-219 | 2026-10-30 | Mail writes every new message, reply, forward, and draft in Mail's own compose window through Accessibility, so it arrives as ordinary mail (no quote around the text); when the screen is off or locked or Accessibility is missing it refuses plainly and never falls back to scripted text; nothing specific to one person's accounts | spec 008 plan D6 |
| DL-233 | 2026-11-01 | Mail writes and sends with the lid closed or the display off; it refuses only while the Mac is locked (its window works unlocked with the lid closed, not while locked; checked live); reverses the 2026-10-30 refusal "when the screen is off" | spec 008 plan D6 |
| DL-238 | 2026-11-01 | Mail can answer a message that has copies in other mailboxes (same sender and subject, sent within 5 minutes count as one message); a copy from another sender or time still blocks it (2% of a month's mail was blocked) | spec 008 plan D6 |
| DL-242 | 2026-11-02 | While the Mac is locked, email can be queued in a tool of its own (mail_queue: add, list, cancel) and is sent at the next unlock through Mail's window, the Owner notified; mail_send's locked answer names it so Claude decides with the Owner | spec 008 FR-835 to FR-837, plan D10 |
| DL-243 | 2026-11-02 | A queued email whose try sent nothing stays queued and is tried again in five minutes and at the next unlock, up to three tries; the notification is plain sentences, and the list shows the last failure | ("fix the queue"), spec 008 FR-838, plan D10 |
| DL-245 | 2026-11-02 | Writing email while the Owner uses the Mac: Mail made, filled, and sent by its scripting with Mail behind, never in front ("make the mail less intrusive"; supersedes the short moments below) | spec 008 FR-840 |
| DL-246 | 2026-11-02 | Writing email while the Owner uses the Mac: Mail in front only for two short moments (opening ~0.5 s, sending ~1 s), the window off-screen and typed into in the background, after a pause in the Owner's typing | ("Two short blinks"), spec 008 FR-840 |
| DL-256 | 2026-11-02 | When Mail doesn't answer, Latchkey looks for Mail's own alert: one with a single button is pressed and the Owner told; any other is named, with its buttons, for someone at the Mac | ("if exchange doesn't accept our messages, that's our issue"; "just do things without asking"), spec 008 FR-839, plan D11 |
| DL-281 | 2026-11-05 | Mail sends, replies, forwards, and saves drafts without attachments through its scripting with no window, the text put in as a Mail signature that exists for about a second (arrives unquoted, above the quote; checked live): works locked, with the lid closed, and without Accessibility, Mail never forward. Attachments use Mail's window while it can be used; while it can't, a new message with files goes by scripting (files above the text) and a reply or forward with files is refused, naming mail_queue. Reverses "scripting never composes" (2026-10-30) and narrows the 2026-11-02 locked refusal | ("add everything missing"), spec 008 FR-835, FR-841 to FR-845, plan D6a |

## Consequences

New decisions get their own ADR; these tables take no new rows. A row replaced later says so in
its own text or in the ADR that replaced it.

## Confirmation

`script/process-check` checks the rows' cited paths and links with every other doc; the
requirements each row names carry their own tests.

## Retirement proof

None needed: this is the record. A row is retired by a new ADR that says it replaces `DL-NNN`.

## Reversal plan

None: the record stays.
