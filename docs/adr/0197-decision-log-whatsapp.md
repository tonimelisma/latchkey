# 0197. Decision log: WhatsApp

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-11-02 to 2026-11-05 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
whatsApp, whose current behavior is in [the whatsapp requirements](../requirements/whatsapp.md). Each row keeps its alias `DL-NNN`, its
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
| DL-252 | 2026-11-02 | WhatsApp sends right away, Mac locked or not; never queued until the next unlock | spec 012 FR-1210, FR-1212 |
| DL-253 | 2026-11-02 | WhatsApp sends to people and groups, with photos and files | spec 012 FR-1214 |
| DL-254 | 2026-11-02 | WhatsApp reads from the desktop app's database when present, else Latchkey's own linked device (withdrawn 2026-11-04, below) | spec 012 FR-1221 |
| DL-255 | 2026-11-02 | WhatsApp setup says in one sentence that WhatsApp's terms forbid automated messaging and a ban is possible | spec 012 FR-1232 |
| DL-257 | 2026-11-03 | WhatsApp is Latchkey's own linked device: WhatsApp Web in a hidden page, driven through WhatsApp Web's own functions, kept open; linking also by a code typed on the phone (`whatsapp_link`) (withdrawn 2026-11-04, below) | Claude, after the maintainer said to complete the work without asking; spec 012 plan D1 to D7, FR-1205 |
| DL-258 | 2026-11-04 | WhatsApp uses only what the Owner linked themself: no device of Latchkey's own, no link codes; its stored data is deleted at the next start | (after WhatsApp logged out every linked device of his account), spec 012 FR-1206, FR-1207 |
| DL-259 | 2026-11-04 | WhatsApp sends through the Owner's WhatsApp Web tab in Safari first, else through WhatsApp for Mac's window (text to a person, Mac unlocked) | ("Safari tab first, window as fallback"), spec 012 FR-1215 |
| DL-260 | 2026-11-04 | WhatsApp reads from WhatsApp for Mac's database while it runs, else the Safari tab, else the database marked old | ("Read the Safari tab"), spec 012 FR-1222 |
| DL-261 | 2026-11-04 | The first live WhatsApp test on the rebuilt design is the same day, one message per way | ("Today, one message"), spec 012 tasks T12 |
| DL-262 | 2026-11-04 | WhatsApp sends only through Safari, opening WhatsApp Web in a background tab when none is; WhatsApp for Mac's window is removed (it works only unlocked); reading its database stays | ("scrap that in lieu of the web approach"), spec 012 FR-1208, FR-1215 |
| DL-284 | 2026-11-05 | WhatsApp: replies (quoting a message), reactions (react, unreact), and deleting (for me, or for everyone when WhatsApp allows) on both paths, through a new `whatsapp_change` and `reply_to`; every message shows WhatsApp's own id; "me" is the Owner's own chat, found by account, never by name; reading through Safari adds older history from WhatsApp for Mac's database. WhatsApp for Mac's window is the fallback again when the Safari tab can't be used (reverses the 2026-11-04 removal): groups, people without a known number, files, replies, only while the Mac is unlocked, every action bound to the chat and message by id and confirmed in its database | ("add everything missing"; working functionality outranks older decisions), spec 012 FR-1240 to FR-1250, plan D3b, D5 |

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
