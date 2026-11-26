# What Latchkey can do, and when

Every use case Claude has on a Mac, tried through the hosted relay by a fresh Claude Code in
each screen state: unlocked, locked (screen on), lid closed while still unlocked (the first
minutes), and lid closed and locked. The display asleep on an unlocked Mac isn't a state of its
own: it lasts only the minutes before the screen lock, and on the maintainer's Mac it never came up in a
day of waiting (dropped by the maintainer, 2026-11-04).

Kept by hand. The table is from the last runs of the screen-state kit, now retired (spec 016,
2026-11-26); what covers each use case now (a test, a sandbox Mac check, an eval task, or the maintainer's
conditions) is in `docs/regression-coverage.md`, "Use cases". A row changes only with a new
result seen in that state on the installed app, quoted with its version and date. ✅ works,
⛔ refuses and says why, ❌ fails, ↷ not tried because an earlier step failed, — not run in that
state yet.

Checked: unlocked: 2026-11-02 22:13:50 (app 0.8.95); locked: 2026-11-03 08:03:04 (app 0.8.100); lid_closed: 2026-11-03 21:08:35 (app 0.8.103); lid_closed_locked: 2026-11-02 13:27:34 (app 0.8.78).

Rows for what was removed on 2026-11-07 (Mail, WhatsApp sending, Notes' window editing, Messages' window actions, Reminders' window setters; the maintainer: Latchkey never disturbs the user) were taken out by hand; the rest is from the runs above.

| Use case | Unlocked | Locked | Lid closed | Lid closed, locked |
|---|---|---|---|---|
| **Notes** | | | | |
| List folders and recent notes | ✅ | ✅ | ✅ | ✅ |
| Search notes | ✅ | ✅ | ✅ | ✅ |
| Read a note | ✅ | ✅ | ✅ | ✅ |
| Create a note in a chosen folder | ✅ | ✅ | ✅ | ✅ |
| Create a note in the default folder | ✅ | ✅ | ✅ | ✅ |
| Add text to the end of a note | ✅ | ✅ | ✅ | ✅ |
| Change one passage in a note | ✅ | ✅ | ✅ | ✅ |
| Replace a note's text | ✅ | ✅ | ✅ | ✅ |
| Rename a note | ✅ | ✅ | ✅ | ✅ |
| Create a folder | — | — | ✅ | — |
| Move a note to another folder | ✅ | ✅ | ✅ | ✅ |
| Create a note in a folder that doesn't exist yet | ✅ | ✅ | ✅ | ✅ |
| Delete a note | ✅ | ✅ | ✅ | ✅ |
| Delete a folder | ✅ | ✅ | ✅ | ✅ |
| **Messages** | | | | |
| List recent conversations | ✅ | ✅ | ✅ | ✅ |
| Search all messages | ✅ | ✅ | ✅ | ✅ |
| Read a conversation | ✅ | ✅ | ✅ | ✅ |
| Send a text | ✅ | ✅ | ✅ | ✅ |
| Send a file | ✅ | ✅ | ✅ | ✅ |
| **Files** | | | | |
| List a folder | ✅ | ✅ | ✅ | ✅ |
| Search with Spotlight | ✅ | ✅ | ✅ | ✅ |
| Create a folder | ✅ | ✅ | ✅ | ✅ |
| Write a new file | ✅ | ✅ | ✅ | ✅ |
| Add to a file | ✅ | ✅ | ✅ | ✅ |
| Change one passage in a file | ✅ | ✅ | ✅ | ✅ |
| Read a text file | ✅ | ✅ | ✅ | ✅ |
| See a file's details | ✅ | ✅ | ✅ | ✅ |
| Copy a file | ✅ | ✅ | ✅ | ✅ |
| Move or rename a file | ✅ | ✅ | ✅ | ✅ |
| Read a PDF | ✅ | ✅ | ✅ | ✅ |
| See an image | ✅ | ✅ | ✅ | ✅ |
| Move to the Trash | ✅ | ✅ | ✅ | ✅ |
| **Shell** | | | | |
| Run a command | ✅ | ✅ | ✅ | ✅ |
| Run a long command and check on it | ✅ | ✅ | ✅ | ✅ |
| Type into a running command | ✅ | ✅ | ✅ | ✅ |
| Stop a running command | ✅ | ✅ | ✅ | ✅ |
| List running commands | ✅ | ✅ | ✅ | ✅ |
| Write outside the allowed places (declared) | ✅ | ✅ | ✅ | ✅ |
| Reach a device on the home network | ✅ | ✅ | ✅ | ✅ |
| Reach the internet | ✅ | ✅ | ✅ | ✅ |
| Open an app through macOS | ✅ | ✅ | ✅ | ✅ |
| **Browser (Safari)** | | | | |
| Open a page | ✅ | ✅ | ✅ | ✅ |
| Read the page showing | ✅ | ✅ | ✅ | ✅ |
| Click a link on the same site | ✅ | ✅ | ✅ | ✅ |
| Go back | ✅ | ✅ | ✅ | ❌ Tool returned error: page didn't load, NSURLErrorDomain -999. A follow-up title check showed Apple Inc. page anyway. |
| Run JavaScript in the page | ✅ | ✅ | ✅ | ✅ |
| Click a link to another site | ✅ | ✅ | ✅ | ✅ |
| Type into a field and submit | ✅ | ✅ | ✅ | ✅ |
| List tabs | ✅ | ✅ | ✅ | ✅ |
| Screenshot of the page | ✅ | ✅ | ✅ | ✅ |
| Close Claude's page | ✅ | ✅ | ✅ | ✅ |
| **Computer control** | | | | |
| See the screen | ✅ | — | ✅ | ⛔ The Mac has no screen on right now (lid closed, no monitor connected), so Claude can't see or use the screen. |
| Read the front window's buttons and text | ✅ | — | ✅ | ⛔ The Mac has no screen on right now (lid closed, no monitor connected), so Claude can't see or use the screen. |
| List running apps | ✅ | — | ✅ | ✅ |
| Press a key | ✅ | — | ✅ | ⛔ The Mac has no screen on right now (lid closed, no monitor connected), so Claude can't see or use the screen. |
| **Calendar** | | | | |
| List calendars and the week ahead | ✅ | ✅ | ✅ | ✅ |
| Search events | ✅ | ✅ | ✅ | ✅ |
| Find free time | ✅ | ✅ | ✅ | ✅ |
| Create an event with an alert | ✅ | ✅ | ✅ | ✅ |
| Read an event in full | ✅ | ✅ | ✅ | ✅ |
| Move an event | ✅ | ✅ | ✅ | ✅ |
| Make an event repeat | ✅ | ✅ | ✅ | ❌ Update answer showed no repeat marker, so the repeat was not confirmed. I did not re-read the event before deleting it. |
| Delete an event | ✅ | ✅ | ✅ | ✅ |
| **Reminders** | | | | |
| List lists and open reminders | ✅ | ✅ | ✅ | ✅ |
| Create a list | ✅ | ✅ | ✅ | ✅ |
| Create a reminder with a due time | ✅ | ✅ | ✅ | ✅ |
| Change a reminder | ✅ | ✅ | ✅ | ✅ |
| Complete and reopen | ✅ | ✅ | ✅ | ✅ |
| List completed reminders | ✅ | ✅ | ✅ | ✅ |
| Delete a reminder | ✅ | ✅ | ✅ | ✅ |
| Delete a list | ✅ | ✅ | ✅ | ✅ |
| **Contacts** | | | | |
| List groups and count | ✅ | ✅ | ✅ | ✅ |
| Search contacts | ✅ | ✅ | ✅ | ✅ |
| Read a card in full | ✅ | ✅ | ✅ | ✅ |
| Create a card | ✅ | ✅ | ✅ | ✅ |
| Change a card | ✅ | ✅ | ✅ | ✅ |
| Create a group | ✅ | ✅ | ✅ | ✅ |
| Add a card to a group | ✅ | ✅ | ✅ | ✅ |
| Remove a card from a group | ✅ | ✅ | ✅ | ✅ |
| Rename a group | ✅ | ✅ | ✅ | ✅ |
| Delete a group | ✅ | ✅ | ✅ | ✅ |
| Delete a card | ✅ | ✅ | ✅ | ✅ |
| **Location & Maps** | | | | |
| Where the Mac is | ✅ | ✅ | ✅ | ✅ |
| Find places nearby | ✅ | ✅ | ✅ | ✅ |
| Directions and driving time | ✅ | ✅ | ✅ | ✅ |
| Transit time | ✅ | ✅ | ✅ | ✅ |
| Look up an address | ✅ | ✅ | ✅ | ✅ |
| Name a place from coordinates | ✅ | ✅ | ✅ | ✅ |
| **Nothing left behind** | | | | |
| No test notes or folders left | ✅ | ✅ | ✅ | — |
| No test cards or groups left | ✅ | ✅ | ✅ | — |
| No test events left | ✅ | ✅ | ✅ | — |
| No test reminders or lists left | ✅ | ✅ | ✅ | — |

## Not offered

- Messages: Delete or react to a message
- Mail: Create, rename, or delete mailboxes; Delete a draft
- Shell: Scripting other apps (osascript) or starting background services (by design)
- Calendar: Invite people or answer invitations (macOS doesn't allow apps to)
- Reminders: Flags, tags, and subtasks (macOS doesn't allow apps to)
