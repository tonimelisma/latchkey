# 0193. Decision log: notes and Messages

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-10-22 to 2026-11-22 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
notes and Messages, whose current behavior is in [the notes-messages requirements](../requirements/notes-messages.md). Each row keeps its alias `DL-NNN`, its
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
| DL-061 | 2026-10-22 | System info / battery_status removed; first capability is Notes + Messages | FR-063 (withdrawn), spec 002 |
| DL-062 | 2026-10-22 | Work longer than Claude's 240 s limit: a start tool and a check tool (job ID) | spec 002 research |
| DL-063 | 2026-10-22 | Notes: read, search, create, edit, delete (to Recently Deleted) | spec 002 FR-101 to FR-103 |
| DL-064 | 2026-10-22 | Messages: read all history, search, send text and attachments; contact names | spec 002 FR-110 to FR-113 |
| DL-065 | 2026-10-22 | Levels Off / Read only / Read & write per capability; start at Read & write | spec 002 FR-120, FR-121 |
| DL-066 | 2026-10-22 | No Latchkey-side approvals or limits; Claude's apps handle approval; others' text is labeled | spec 002 FR-114, FR-115 |
| DL-067 | 2026-10-22 | Notifications for changes; recent activity in the menu; busy indicator | spec 002 FR-130 to FR-132 |
| DL-068 | 2026-10-22 | Images from notes and messages on request | spec 002 FR-104, FR-113 |
| DL-069 | 2026-10-22 | Spec 002 approved as is; message attachments may be any file the Mac can read | spec 002 plan |
| DL-070 | 2026-10-22 | Notes changes through AppleScript only (no Shortcuts, no typing); checklists Claude writes appear as ☐/☑ | spec 002 FR-107, plan D3 |
| DL-071 | 2026-10-22 | Claude can also edit a passage of a note; any change that would lose checklists, images, or tables is refused with the reason | spec 002 FR-102, FR-106 |
| DL-072 | 2026-10-22 | Automation (Notes) and Contacts are asked for in the setup window, never when a request arrives (a prompt would wait on an unattended Mac) | spec 002 FR-140, plan D4, D5 |
| DL-073 | 2026-10-22 | Message attachments are copied to a visible Pictures/Latchkey folder and sent from there (Messages delivers scripted attachments reliably only from Pictures); copies older than a day are removed | spec 002 FR-112, plan D3 |
| DL-074 | 2026-10-22 | Live check of sending: one test message with a tiny image to the maintainer's own address after the new app is installed | spec 002 tasks T140 |
| DL-151 | 2026-10-26 | Recent activity shows the newest five, then Show All Activity… (the window with the full list); each names what was acted on (command, file, page). Replaces three plus a "More Activity" submenu: one way to see more | spec 002 FR-131 |
| DL-227 | 2026-10-27 | Notes can delete a folder (its notes go to Recently Deleted); Messages attachment copies are removed once sent; Claude's Safari window closes after 30 minutes unused | spec 002 FR-152, FR-153, spec 005 FR-411 |
| DL-234 | 2026-11-01 | Messages sends to a conversation the database files as `any;-;…` by trying the id with each service, then the person's address over iMessage | spec 002 |
| DL-237 | 2026-11-01 | Notes can create folders, move notes between folders, and rename notes; a note created or moved into a missing folder makes it (default account) | ("move note into folder"), spec 002 FR-154 |
| DL-277 | 2026-11-04 | Notes with checklists, links, images, or tables are changed in Notes' own window (in place, in the background); Claude's checklists are real ones; ticking brings Notes forward for about a second. Reverses the 2026-10-22 refusal and ☐/☑ items | ("Yes, build it"), spec 002 FR-106, FR-107 (withdrawn), FR-155 to FR-159 |
| DL-280 | 2026-11-05 | Messages does everything its window offers: new named groups and inline replies (`messages_send` people/name, reply_to), tapbacks given and taken back, editing (15 min) and unsending (2 min) own iMessages, deleting messages and conversations to Recently Deleted, naming groups (new tool `messages_change`, 32 tools); all through Messages' window with Accessibility in the background, refused at once while the Mac is locked; checked against the conversation the window shows and done only on a single matching message; answered done only once chat.db shows it. Reading shows tapbacks, replies, edits, unsent messages, and every message's id. A person with several numbers and no conversation gets the iMessage-known one, else the mobile one, named in the answer (supersedes "return the choices" for one person, 2026-10-22) | ("add everything missing, including reactions and deleting messages"), spec 002 FR-170 to FR-178, plan D3b, research "Messages' window" |
| DL-287 | 2026-11-05 | Notes' window editing and Messages' window actions are switched off until they work on the real Mac; features ship only after working there; no background helpers; live tests cleaned up by their own teardown | ("FOLLOW IT TO THE LETTER"), spec 002 |
| DL-288 | 2026-11-06 | Notes checklist editing on again: checklists and ticks through Notes' Format menu with Notes in front for about a second, each line read back before answering; proven on the real Mac with the five checklist cases | ("FOLLOW IT TO THE LETTER"), spec 002 plan D3a |
| DL-289 | 2026-11-07 | Messages' window actions on again (new groups, tapbacks, inline replies, edits, unsend, delete, naming groups), proven on the real Mac; naming a group brings Messages forward for about a second under the same guard as Notes (after a pause in input, stopped by the Owner's input, the front given back), since its name box takes text only then; on failure the name box is closed unsaved | ("clean up the worktrees and finish the work"; Notes precedent 2026-11-06), spec 002 FR-172, FR-177, FR-179, research "Messages' window" |
| DL-294 | 2026-11-07 | WhatsApp stays read-only from WhatsApp for Mac's database, even when out of date; no WhatsApp sending. Notes with checklists, links, or images: the iCloud.com route (the maintainer's choice, with his approval per web session under Advanced Data Protection) was probed and stopped, its editor takes no input without WebKit's private interfaces; such notes stay read-only | ("better than nothing"; "iCloud.com with approval"), spec 002 research |
| DL-332 | 2026-11-22 | Codes are Claude's: Latchkey no longer reads Messages or Mail for sign-in codes. Claude reads a texted code with the Messages tools and deletes that text with a new messages_delete (one message, through Messages' window in the background, at the next unlock while locked); an emailed code with its own email tool, else a new Mail capability that only finds, reads, and archives recent emails in Apple Mail (read only and archive; spec 008 otherwise stays withdrawn). logins_fill types a code Claude passes or the one from Passwords | ("The agent reads the messages, archives them etc, sets a wait period they like etc"; "Give Claude a delete"; "Claude reads Apple Mail"), spec 002 FR-162, spec 008 FR-850 to FR-853, spec 013 FR-1375 |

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
