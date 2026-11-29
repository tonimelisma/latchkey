# 0195. Decision log: signing in

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-11-04 to 2026-11-24 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
signing in, whose current behavior is in [the sign-in requirements](../requirements/sign-in.md). Each row keeps its alias `DL-NNN`, its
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
| DL-286 | 2026-11-04 | Facebook Messenger: read and send, through facebook.com/messages in Safari (after checking all chats show there), sending through Messenger's own functions in the page, first live send to a person the maintainer named | (answers to four questions; spec 013 not yet written) |
| DL-313 | 2026-11-20 | Spec 013, signing in by itself (draft for review): Latchkey's own browser and Claude's Safari tabs sign in with copies of the Owner's existing passwords and verification codes, filled by Latchkey, never seen by Claude; never passkeys of Latchkey's own on the Owner's accounts | ("we're not registering secondary passkeys to sites. that'll mess up everything"; "All three", "When Claude asks", "Also Claude's Safari tabs"), spec 013 FR-1320, FR-1322 |
| DL-314 | 2026-11-20 | Sign-ins come from Passwords' CSV export for now (passwords and codes, no passkeys); passkeys wait for the paid Apple Developer Program, which Apple requires for its export to another app | ("CSV file for now"), spec 013 FR-1300, FR-1330 |
| DL-315 | 2026-11-20 | Sign-in is its own setting, On by default; the export is a setup step; a weekly reminder to export again is a notification, never a window in front (Passwords can't be scripted and needs Touch ID, so it can't be automated); Claude can list the sites, with user names | ("own switch… on by default, sync part of onboarding and periodic reminder… claude can list the site it can sign in to"; "can't that be automated without front window"), spec 013 FR-1301, FR-1304, FR-1326, FR-1340 |
| DL-316 | 2026-11-20 | A sign-in fills only on its site and its subdomains, https, never in another site's frame; a failed sign-in may be tried once more, then refused until the next import | ("Its site and subdomains", "Try once more"), spec 013 FR-1321, FR-1324 |
| DL-317 | 2026-11-20 | Latchkey runs Passwords' export itself when the Owner clicks Export (setup, menu, or the weekly reminder): it opens Passwords, works the menu, confirmation, and save, imports and deletes the file, and closes Passwords; the Owner only approves with Touch ID. Passwords comes to the front for this because the Owner clicked; never started by Latchkey alone, only while unlocked | ("latchkey needs to export the CSV itself automatically"; "One touch, when you click"; fully automatic is impossible: no scripting, Touch ID on every export), spec 013 FR-1301, FR-1306 |
| DL-318 | 2026-11-21 | Sign-in is two tools: `logins_find` (read-only: sites, user names, whether a code is held) and `logins_sign_in` (fills and sends on Claude's page); both only while Sign-in is On | ("A tool of its own", then "Two: logins_find + logins_sign_in" after the MCP research: read-only tools are approved without asking), spec 013 FR-1320, FR-1326, contracts/login-tools.md |
| DL-319 | 2026-11-21 | The Passwords export shows the step it's on in Latchkey's menu and Settings, and says how it ended in a notification (the import's count, or why it stopped) | ("why is there no progress indicator? … How do I know it's complete?"), spec 013 FR-1301, plan D3 |
| DL-321 | 2026-11-21 | Emailed sign-in codes: Claude is asked first whether it can read the owner's email with its own tool and passes the code (no Apple Mail search when its tool can't find it); only without such a tool does Latchkey read Apple Mail's files (starting Mail hidden); after a sign-in that worked, the code email is marked read and archived through Mail's scripting while unlocked, also when Claude found it (if Mail has it), else Claude archives it | ("Email and SMS both"; "Mark read, archive"; "always prefer direct MCP instead of Apple Mail tricks… Ask the agent specifically if they can access emails"; "yes, script Mail for archiving anyway"), spec 013 FR-1364 to FR-1367, plan D12 |
| DL-322 | 2026-11-21 | A sign-in code a site texts is taken from Messages (any new text with a 4–8 digit code after the sign-in began, used once; not while Messages is Off) and filled by Latchkey; one call waits up to 45 s, later calls up to 2 minutes in all; the text is then deleted in Messages' window in the background, at once while unlocked, else at the next unlock (an exception to never-disturb) | ("Ensure you can use OTP. Mark them read and archive/delete after use"; then "Delete at once when unlocked", "Any new code text"), spec 013 FR-1360 to FR-1363, plan D11 |
| DL-323 | 2026-11-21 | For a site Latchkey holds a password for, its own browser signs in with its own session and copies none of Safari's cookies (locked or unlocked, also while unlocked instead of a Safari tab); where its own sign-in can't finish (a code it doesn't hold, a check, a refusal), Safari's sign-in as before, until the next export; its own sign-ins are kept across restarts in a Keychain item of Latchkey's (not WebKit's files), a cookie with no expiry 14 days at most; unlock drops only Safari's copies; Remove All and uninstall remove them | ("can it not sync cookies to its own browser for the websites it has login for, so it doesn't log my real browser out?"; then "Own sign-in, cookies as fallback", "Keep, protected", "Latchkey's own browser"), spec 013 FR-1350 to FR-1355, plan D10; amends spec 005 FR-441, FR-442, FR-455, FR-457 to FR-459 |
| DL-324 | 2026-11-21 | A stopped export leaves no file: the save panel is cancelled and checked closed, and for 10 minutes a file of the export's name saved anywhere a panel may put it is wiped, with a notification | ("does it clean up after unsuccessful exports, too, or is a stale file with all my passwords left in my Downloads folder?"), spec 013 FR-1307, plan D3 |
| DL-325 | 2026-11-21 | A sign-in saved for a public suffix (a shared host like herokuapp.com, by the bundled Public Suffix List, MPL 2.0) fills on its own host only; the page's site is decided from the browser's own address, never the page's scripts, and Latchkey's own browser fills from a script world of its own | Security review of the build (2026-11-21), spec 013 FR-1321, FR-1328, research "Building it" |
| DL-331 | 2026-11-22 | Codes experiment: logins_fill can also take a texted or emailed code two more ways, for comparison with Claude reading it: `code_from` (Latchkey finds the newest unused code for the site since the password it typed, types it unseen, and deletes the text or archives the email) and `check_code` (Claude's code typed only when a recent message for the site holds it, then cleaned up the same way). Each way is run on many sites, non-bank sites first, then banks one at a time | ("test all approaches for robustness on a wide variety of web sites, and inform me what the results are"; "once all non-bank sites are incredibly robust, then try one bank at a time, ensure each works"), spec 013 FR-1376 |
| DL-333 | 2026-11-22 | Signing in is Claude's: the one-call sign-in that guessed what each page meant (signed in, refused, code page, check, when to switch to Safari) is replaced by logins_fill, which only types the saved user name, password, or a code into the field Claude names, presses the button Claude names, and empties what it typed; Claude reads the page and presses the site's other buttons itself. No cap on password fills (no refusal count). A site is never switched to Safari's sign-in by Latchkey, and nothing is remembered: Claude moves a page into Safari with sign_in_again while unlocked, fresh in each chat. Nothing waits for a code: Claude calls again. A code's text or email is cleaned up right after it is typed | ("Shouldn't the code just provide what's happening in the browser and the agent makes the presumptions?"; "Fill-only tool", "No cap", "Decide fresh each time", "Shouldnt tve agent do that too?", "Right after typing it"), spec 013 FR-1371 to FR-1374, contracts/login-tools.md |
| DL-334 | 2026-11-22 | When a site turns away Latchkey's own background browser (a check, or a sign-out after the code), Claude is told the sign-in may work in Safari (since 2026-11-25: a bug in Latchkey, sent as a problem report), and what to do: call again in the Safari tab of Claude's while unlocked, or tell the owner and try once the Mac is unlocked. Pages in that browser are told of a browser-sized window, as Safari tells its pages; no stand-ins for Safari's own objects or Apple Pay | ("ensure the agent gets proper guidance", "change the background tab to be more real so this legitimate use case can work. don't do anything malicious"), spec 013 FR-1369, spec 005 FR-462, research.md |
| DL-358 | 2026-11-23 | logins_fill never finds a button by its words: Claude names the field and the button; where the button appears only after typing (Airbnb), Claude types the code itself with browser_act | ("the MCP does not guess button names and is instead used by the agent to drive the web page login"), spec 013, `.claude/rules/tool-design.md` |
| DL-376 | 2026-11-24 | A site that silently turns Latchkey's browser away at sign-in (the same page back, no error) is left to Claude to judge, guided by logins_fill's description; no detection in the tool | ("keep the rule, provide hints to claude. this is a deterministic tool that doesn't have any smarts about this, and can't detect what's going on"), spec 013 FR-1373 |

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
