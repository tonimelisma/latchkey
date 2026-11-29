# 0184. Decision log: calendar, Reminders, Contacts, Location and Maps

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-10-26 to 2026-11-23 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
calendar, Reminders, Contacts, Location and Maps, whose current behavior is in [the calendar-reminders-contacts-location requirements](../requirements/calendar-reminders-contacts-location.md). Each row keeps its alias `DL-NNN`, its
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
| DL-155 | 2026-10-26 | Calendar, Reminders, Contacts, and Location & Maps added, with macOS's own frameworks only and no developer account; weather left out (WeatherKit needs a paid account). Reverses the 2026-10-22 roadmap line for Calendar, Reminders, and Contacts | spec 007 |
| DL-156 | 2026-10-26 | Calendar, Reminders, and Contacts: Claude may create, change, and delete at Read & write (deleted events and reminders can't be recovered; invitations can't be sent, macOS doesn't allow it; reversed 2026-11-05, below) | spec 007 FR-703, FR-712, FR-722 |
| DL-157 | 2026-10-26 | Four switches: Calendar, Reminders, Contacts (Off / Read only / Read & write), Location & Maps (Off / On); all start on after the update; the Contacts switch doesn't affect names in Messages | spec 007 FR-741, FR-745 |
| DL-179 | 2026-10-28 | Claude can delete a reminder list only by giving how many reminders it holds (open and completed); a wrong number is refused with the actual count | spec 007 FR-713 |
| DL-180 | 2026-10-28 | Claude can create, rename, and delete contact groups and add or remove cards; deleting a group keeps its cards | spec 007 FR-723 |
| DL-279 | 2026-11-05 | Reminders' flags, tags, subtasks, and sections: read from Reminders' database (read-only, Full Disk Access), changed in the Reminders app's window through Accessibility (subtasks and tags in the background; flags and sections bring Reminders forward for a moment); a locked Mac is answered at once with nothing changed; a reminder moving lists takes its subtasks along. Reverses plan D2's EventKit-only Reminders and the tool's "flags, tags, and subtasks aren't available to apps" | ("add everything missing"), spec 007 FR-714 to FR-719, plan D7 |
| DL-282 | 2026-11-05 | Claude can accept, say maybe to, or decline invitations (with a note), invite and uninvite people by email on new and existing events, and change or delete events others organized (only the Owner's copy changes, and the answer says so), through the EventKit calls Calendar itself uses (undocumented; works locked and lid closed), with Calendar's window through Computer control as the fallback. Reverses the 2026-10-26 "invitations can't be sent" refusal (FR-704) | ("add everything missing"), spec 007 FR-704 to FR-708, plan D7, research "Invitations" |
| DL-283 | 2026-11-05 | Exception to Constitution IV: Calendar invitations may use the undocumented EventKit calls Calendar itself makes (listed under principle IV), since no public API exists; each checked before use and read back | ("Allow the exception"), docs/adr/0001-constitution.md IV, spec 007 plan D7 |
| DL-356 | 2026-11-23 | maps_find with near lists only places within 50 km, else says nothing was found nearby | ("Only nearby, else none"), spec 007 FR-732a |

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
