# Core: connect the AI to the Mac: requirements

Spec 001. The how is in [the design](../design/core.md), each decision in [the ADRs](../adr/README.md) of plan 001.
Each requirement is one `- **ID**` item ending `[verified]` (a test carries
`Validates: <ID>`) or `unverified: <why>`. Withdrawn requirements are kept, undeclared, at
the end as the record. Some items still carry dated notes of how they came to be; the
requirement is the sentence they qualify.

Status: Draft for review
Scope: the connection, sign-in, pairing, keep-awake, status, and one hello-world tool (`battery_status`).
Out of scope: files, Notes, iMessage, shell, browser and computer control (each gets its own spec).

This document says WHAT and WHY. Technology choices live in `docs/design/core.md`.

## Problem

People want their AI, on any device, to act on their own Mac. Its web and phone apps run in the
cloud and cannot reach a laptop behind a home router. Laptops also fall asleep, run out of battery,
and go offline, and when they do, the person using the AI should find out immediately instead of
waiting on a stalled request.

## Users

- **Owner**: installs the Mac app, owns the account, uses the AI on web, desktop, and phone.
- **Self-hoster**: an Owner who runs their own relay instead of the hosted one.

One Owner has one Mac in this spec (several Macs and Linux servers since spec 010).

## User stories

Priorities: P1 must ship together as the first usable version. Each story is independently testable.

### US1 (P1): Ask the AI about my Mac from my phone
As an Owner, I add one URL to the AI once, and from then on the AI on web, desktop, and phone can
call tools on my Mac.

Acceptance scenarios:
1. Given the Mac app is paired and online, when I ask the AI on my phone "what's my laptop's
   battery?", then the AI calls `battery_status` and reports the live percentage and charging state.
2. Given I added the connector on my AI service's website, when I open the AI on my phone and desktop,
   then the connector is already there without adding it again.
3. Given my Mac is behind a home router with default settings, when I set everything up, then I
   never configure the router, open a port, or install anything besides the Mac app.

### US2 (P1): Find out immediately when my Mac is unreachable
As an Owner, when my Mac is off, asleep, frozen, or has no network, the AI tells me right away and
tells me why, instead of hanging.

Acceptance scenarios:
1. Given the Mac has been shut down, when the AI calls any Mac tool, then within the response
   deadline the AI receives "Your Mac is offline since <time>" plus the last known battery and the
   reason if known.
2. Given the Mac went to sleep because of low battery, when the AI calls a tool, then the answer
   says it went to sleep for low battery and at what percentage.
3. Given the Mac is online but a tool call takes longer than its deadline, when the deadline
   passes, then the AI receives a timeout error and the Mac is told to cancel the call.
4. Given the Mac is offline, when the AI lists tools or calls `laptop_status`, then those still
   work, and the connector does not appear broken or signed out in the AI.

### US3 (P1): My Mac stays awake, safely
As an Owner, my Mac stays awake whether on battery or power and with the lid open or closed, but
sleeps rather than draining to zero or overheating.

Acceptance scenarios:
1. Given keep-awake is on, when I close the lid on battery, then the Mac stays awake and reachable.
2. Given keep-awake is on with the lid closed, when I plug in or unplug the charger, then the Mac
   stays awake.
3. Given the battery falls below the threshold while on battery, when that happens, then the Mac
   reports "going to sleep: low battery" to the relay, turns keep-awake off, and is allowed to sleep.
4. Given the Mac reaches a serious thermal state while keep-awake is on, when that happens, then it
   reports "going to sleep: too hot" and is allowed to sleep.
5. Given I quit or uninstall the app, when that happens, then normal sleep behavior is restored.

### US4 (P2): Sign up and sign in with a passkey
As an Owner, I create an account and sign in with a passkey only. If I lose my passkeys, I recover
with a link sent to my email.

Acceptance scenarios:
1. Given I am new, when I sign up, then I give an email and create a passkey; no password exists.
2. Given the AI asks me to connect the connector, when I approve, then I sign in with my passkey
   and the AI is connected.
3. Given I lost all passkeys, when I request recovery, then I get an emailed link that lets me
   register a new passkey, and the link works once and expires.

### US5 (P2): Pair my Mac with my account
As an Owner, I link the Mac app to my account without copying tokens around, and I can unlink it.

Acceptance scenarios:
1. Given a fresh install, when I click "Connect" in the menu bar app, then my browser opens, I sign
   in with my passkey, and the app shows "Connected".
2. Given a paired Mac, when I revoke it from the web account page or click "Disconnect" in the app,
   then the Mac can no longer receive tool calls.

### US6 (P2): Choose what the AI can do on my Mac
As an Owner, I choose in the app which capabilities exist. Anything I turn off is invisible to the AI.

Acceptance scenarios:
1. Given a capability is off, when the AI lists tools, then that capability's tools are absent.
2. Given I turn a capability on or off, when the AI next lists tools, then the list reflects it.

### US7 (P3): See what the AI did
As an Owner, I can see a log of tool calls: when, which tool, outcome, and duration on the account
page, and the full trace with arguments and results in the Mac app.

### US8 (P3): Run my own relay
As a Self-hoster, I run the relay as one container on my own server and point the Mac app at it.

## Requirements

Format: EARS ("When <trigger>, the <system> shall <response>"). IDs are stable; never renumber.

### Reachability
- **FR-001** The system shall let the AI on the web, desktop, and the iOS and Android apps call
  tools on the Owner's Mac through one connector URL added once to the Owner's account with the AI service. unverified: live-only: needs an AI service's real web, desktop, iOS and Android apps signed in to an account with the connector added (the OAuth and MCP flows themselves are FR-040)
- **FR-002** The Mac app shall reach the relay using only outbound connections. [verified]
- **FR-003** The relay shall be reachable at a stable public HTTPS URL that does not change when
  the Mac goes offline or changes networks. unverified: a property of the deployment (the operator's DNS name and TLS certificate), not of the code; the relay only refuses a PUBLIC_URL that is not HTTPS
- **FR-004** When the network changes, the Mac wakes, or the relay restarts, the Mac app shall
  reconnect automatically, without user action. [verified]
- **FR-004a** While it can't reach the relay, a machine shall wait at most 10 seconds between
  attempts (problem report 2026-12-10: the Mac came back 38 seconds after the relay did). [verified]

### Offline and timeouts
- **FR-010** When the AI calls a Mac tool and the Mac is not connected, the relay shall return an
  error result that states the Mac is offline, since when, the last known battery and power state,
  and the reason it went offline if known; when it gave none, the answer says so and that a
  machine that is on reconnects by itself, with how often it tries. [verified]
- **FR-011** The relay shall bound every forwarded tool call with a deadline; when the deadline
  passes, the relay shall return a timeout error to the AI and send a cancel to the Mac. [verified]
- **FR-012** When the Mac stops responding without closing its connection, the relay shall mark it
  offline within a bounded detection window. [verified]
- **FR-013** While the Mac is offline, the relay shall still answer the MCP handshake and the tool
  list (last list the Mac reported); calling a Mac tool returns the offline answer (FR-010). [verified]
- **FR-014** While the Mac is offline, the relay shall keep the Owner's AI connection signed
  in, including refreshing tokens. [verified]
- **FR-014a** When the relay is told to stop (a restart for an update or new settings), it shall
  stop taking new requests at once, let the calls already running on the machines be answered
  (within 8 seconds), and only then disconnect the machines. Why: a hosted relay restart on
  2026-11-27 dropped its Macs first, and a running shell_run failed with "lost its connection
  while the request was running" (problem report; `TestShutdownLetsRunningCallsFinish`). A
  proxy set up as `docs/self-hosting.md` says keeps a request that arrives during the restart until
  the next relay answers, instead of "Bad Gateway". [verified]
- **FR-014b** When the AI calls a machine within 2 minutes of the relay's start, and the machine
  was connected in the 5 minutes before the start and said no goodbye, the relay shall wait up to 20
  seconds for it to reconnect before it answers that the machine is offline, and shall not choose
  another machine only because it reconnected first (problem report 2026-12-10, ADR 0240). [verified]
- **FR-014c** When the relay is told to stop, it shall ask the machines whose calls are running to answer
  now every call that only waits for a command or a page script, and such a machine shall answer it
  with "still running" and leave the command or script going (maintainer 2026-12-30, ADR 0288). Why: such a wait can
  last 3 minutes, and FR-014a gives the calls 8 seconds. [verified]
- **FR-014d** When a machine restarts for an update of its own, it shall say so to the relay, still answer the calls
  it has, and take no more. The relay shall hold a call that the machine didn't take, for up to 40 seconds, and
  give it to the new version; no call shall run twice. While the machine is away, the answer to a call that
  waited in vain shall say that it restarts for an update (maintainer 2026-12-30, ADR 0288). [verified]

### State the relay remembers
- **FR-020** The relay shall record, per Mac: connected or not, last seen time, last known battery
  percentage, power source, charging state, thermal state, keep-awake state, and the reason for the
  last disconnect if the Mac reported one. [verified]
- **FR-065** Every tool result that comes from the Mac shall end with a short line of the Mac's
  state (online, battery, power source, keep-awake, and a warning when the Mac may soon sleep),
  and every answer for a Mac that is away shall say since when and why, so the AI knows the
  laptop's condition as a byproduct of real work. [verified]
- **FR-065a** When the Mac has no battery (a desktop or a virtual Mac), its state line and the
  answer while it is away shall say so instead of a battery level (found by the sandbox Mac,
  2026-11-26: such a Mac was reported as "100% battery"; decided 2026-11-27: "Say no battery"). [verified]
- **FR-065b** The state line of every machine, Mac and Linux server, shall also say the free and whole room of
  its disk (on a server, of each file system that holds `/`, `/home` or `/var`), the memory programs can still get
  and all of it, and the last minute's load and the number of CPUs (maintainer 2026-12-27: "Include health on
  both platforms"). It is at most one heartbeat (15 s) old. What a machine can't read is left out, and a disk that doesn't
  answer shall hold up no answer. The line gives the numbers and judges none. [verified]
- **FR-200** The line of the Mac's state (FR-065) shall always start on a line of its own,
  whatever the result ends with (text with or without a line break at its end, empty text, an
  image, several parts, an error), without a blank line added where the text already ends with
  a line break, and without any change to the result itself. [verified]
- **FR-022** The relay shall record an audit entry for every tool call: time, tool name, the AI
  surface if known, outcome (ok, error, timeout, offline), and duration. The audit itself holds
  no tool arguments; since 2026-11-15 the arguments and results are in the relay's trace files
  (FR-683). [verified]
- **FR-022b** The relay shall write a call's audit entry before it sends the call to a machine,
  and set its outcome and duration from the machine's answer, so that a
  relay that stops while a machine runs a call still has that call in its audit (problem found
  2026-12-08: three shell calls cut off by a relay restart or a lost connection were in the Mac's
  log only, and its audit check reported them missing on the relay for good). [verified]
- **FR-022d** The relay shall record a call that got no answer as offline unless the machine is
  known to have it: a machine that confirms calls (`received`) said so, or the machine doesn't
  confirm calls and the call was sent. Until then a call's entry is offline, and from then until
  its answer an error, also when the relay stops in between (problem found 2026-12-09: a call sent
  on a connection the Mac had lost 20 seconds before was an error in the relay's audit, and the
  Mac's check reported it missing from a log it could never have been in; ADR 0239). [verified]
- **FR-022e** A machine shall confirm each of the AI's calls to the relay (`received`) before the
  call runs: once the call's mark is on disk (FR-667, FR-1050a). A Linux server runs nothing
  when it can't send the confirmation (ADR 0239). [verified]
- **FR-022f** When another database write is in progress, the relay shall wait up to 20 seconds
  for it before a write fails (problem report 2026-12-03: one write took 15 seconds,
  and a call's audit entry was lost after 5). [verified]
- **FR-022c** When a call ends, the relay shall chain its audit entry to the machine's previous
  one: the entry's place in that machine's chain and a SHA-256 hash over the previous entry's
  hash and its own fields, after which the entry never changes. At startup it shall close and
  chain, with the outcome it has (FR-022d), every entry a stopped relay left unfinished (ADR 0236). [verified]
- **FR-022a** The relay shall store an AI app's name only after removing control and
  formatting characters from it and cutting it to 64 characters, since the client chooses it
  (2026-10-25, security review). [verified]
- **FR-023** *Amended 2026-11-15:* the relay shall store tool arguments and results only
  in its trace files (FR-683), never in its database. Was: the relay shall not store tool results. [verified]
- **FR-024** *Amended 2026-10-27:* the relay shall keep audit entries until the account
  is deleted; nothing is deleted by age (FR-630). Was: deleted after 30 days. [verified]
- **FR-025** The relay shall not queue tool calls for later delivery. [verified]
- **FR-026** The Mac app shall keep a full local trace of every tool call it executes, including
  arguments, results, and errors, viewable in the app, stored only on the Mac.
  The app shall keep every entry, images in results included, until the app is uninstalled;
  nothing is deleted by age (decided 2026-10-26; until then entries older than 90 days were
  deleted). Since 2026-11-15 the trace is kept in daily files (FR-680, FR-682). [verified]
- **FR-026a** The Mac app shall store the trace encrypted, with a key only the app can read, so
  other programs on the Mac can't read it (decided 2026-10-24, security scan). [verified]
- **FR-201** The Mac app shall make a new key for the trace only when no key exists at all. If a
  key exists but cannot be read or is not a usable key, the app shall leave it as it is, write
  nothing in its place, and run without the trace until its next start: it shall keep working
  and answering the AI, say in the Activity window in one plain sentence that activity can't be
  shown or recorded and why, and try again each time it starts (decided 2026-10-25, after a read
  that always failed made the app replace the key on 2026-10-24). [verified]
- **FR-202** If the stored pairing exists but cannot be read, the Mac app shall not delete it or
  write over it: it shall start as not paired, record that the pairing is present but unreadable,
  and try again at its next start. Only the Owner disconnecting, uninstalling, or pairing again,
  or the relay revoking the Mac, removes or replaces a stored pairing. [verified]
- **FR-203** Trace entries that can no longer be read (saved with an earlier key) shall never be
  shown as tool calls or counted as failures: the menu's recent activity shall leave them out, and
  the Activity window shall say in one line how many older entries can't be read. They are kept
  like every other entry (FR-026; until 2026-10-26 they were deleted after 90 days). [verified]

### The activity log, kept for good (decided 2026-10-26)
- **FR-610** The Activity window shall show how much disk space the activity log uses. [verified]
- **FR-611** Disconnect This Mac, the relay revoking the Mac, and pairing again shall keep the
  activity log and its key; only uninstalling removes them (FR-077). [verified]
- **FR-612** Each entry recorded from this version on shall carry a keyed checksum over its
  content and the previous entry's checksum, so that removing, changing, or reordering entries
  breaks the chain. When the chain is broken, the Activity window shall warn, naming the first
  entry from which it doesn't hold, and mark the entries that don't check out. Entries recorded
  before this version stay readable and are shown, marked as from before the check. The upgrade
  to the new format shall change all existing entries or none. [verified]
- **FR-613** The Mac app shall keep a small record of the newest entry (its number and checksum)
  in the Keychain, updated with each entry, so that entries removed from the end of the log are
  also detected: the Activity window shall warn that newer entries are missing. A record that
  exists but can't be read shall not be written over and shall not cause a warning of missing
  entries; the window shall say in one line that this check can't be made right now, and the
  app tries again at its next start. A record that is missing while checked entries exist shall
  be said in one line too, and a new record started with the next entry. [verified]
- **FR-614** The Activity window shall load entries a page at a time, newest first, so years of
  entries open quickly, and shall let the Owner search the text of entries, choose one tool, and
  choose a date range. Searching shall work on the decrypted entries inside the app; nothing
  searchable is stored unencrypted (FR-026a stays as it is: the maintainer turned down an unencrypted log
  on 2026-10-26, since shell commands the AI runs could read it). [verified]
- **FR-615** "Export…" in the Activity window shall save the entries the window's search and
  filters currently select as readable JSON Lines (one entry per line: time in ISO 8601 with its
  UTC offset, tool, arguments, result, whether it failed, duration in milliseconds; since
  2026-10-27 also whether it is an action or an event, the call id, and the AI app, FR-633,
  FR-637), to a place the Owner chooses in the standard save dialog. Entries that can't be read are left out.
  Since 2026-11-15 each line is the export line every side writes (FR-686), which adds the format
  version, the source, and the machine's name in front. [verified]
- **FR-616** When the Owner opens the Activity window, the window shall appear at once and fill
  in as the log is read: no work over the whole log (the tamper check, counting unreadable
  entries, searching) shall run on the app's main thread or hold up the window, the menu, or
  recording, and the time the window and the menu wait shall not grow with the size of the log.
  Until the tamper check has finished, the window shall say it is checking and shall not mark
  any entry as checked (2026-10-29).
  Why (2026-10-29): the window once took about 10 seconds to appear (2026-10-27). The timing lines
  added then show, for the installed app on 2026-10-28, 0.2 s from choosing Show All Activity to the
  window and 0.23 s for the first page, so the small-rows change of 2026-10-27 holds; the 10 seconds
  weren't seen again. Reading every step that runs when the window opens found what does grow with
  the log, though: the tamper check and each start asked SQLite for "this key, after this number",
  which it answered by sorting every entry of the key, so the check's sorting grew with the square
  of the log (the whole check took 5 s at 100,000 entries; by estimate, the sorting alone a minute
  or more at a million) and each start read the whole log on the main thread; the menu counted
  unreadable entries over the whole log on the main thread after every call; and the window marked
  entries "checked" before the check had run. A new line says when the window is in front and
  whether the app was active, in case a window opened behind another app is what looked slow.
  [verified]
- **FR-616a** When the Owner chooses Show All Activity or Settings in the menu, the app shall open
  that window in front of the app they are in (problem found 2026-12-10: the Activity window was
  ready in 0.4 s but behind the active app's windows, and in neither the Dock nor Cmd-Tab, until
  the menu was opened again 26 s later). [verified]
- **FR-616b** While a check for updates that the Owner started runs, the app shall stay in the Dock and the app
  switcher until the check and what it led to have ended, so that each of its windows opens in front (problem found
  2026-12-29: the progress window was in front, and the window that offered the update opened behind the other apps').
  A check the app starts by itself never brings a window to the front (Constitution IV). [verified]

### Diagnostic log (decided 2026-10-27)
- **FR-620** The Mac app and its helper shall write to macOS's log, each time it changes: the
  keep-awake decision and whether the sleep setting took effect (with power source, lid, and
  heat), the helper's start, refusals, and errors, the relay connection's connects, closes
  (code and reason), and retries, network changes, sleep, wake, and shutdown, and each macOS
  permission request with its answer and every change in the permissions' states. These lines
  shall carry no message text, tool arguments or results, file names, or the relay's address in
  the clear. Why: keep-awake was silently off for two days (2026-10-25 to 2026-10-27) and nothing
  on the Mac said why. [verified]
- **FR-621** Every macOS permission the setup needs shall be known as allowed, missing, or not
  known yet. The setup window shall open only for steps known to be missing; a paired Mac shall
  wait up to 5 seconds at start for unknown states to settle, and the Permissions tab shall show
  an unknown state as "Checking…". Why: the setup window opened over a finished setup on
  2026-10-27 because Location read "not asked" for a moment at launch. [verified]
- **FR-623** At first run, the setup shall ask for every macOS permission every capability can
  use, whatever each capability's level, so that macOS never asks the Owner a question during use
  (decided 2026-10-31: "If I tell you to do all the allows on first run then do them"). As soon as a
  Mac is paired, the app shall ask each question macOS asks in its own dialog, one after another,
  each waiting for its answer (Notifications, Contacts, Calendars, Reminders, Location, control of
  Notes, Messages, Mail, and Safari, Local Network, and, once Screen Recording is allowed, one
  throwaway screenshot for macOS's direct screen access question), then open System Settings at
  the first switch only the Owner can turn on, and each time one is turned on, open the page of
  the next. The setup window shall have four steps (2026-10-31, after a review against Apple's
  guidelines found seventeen steps unwieldy): connect; answer macOS's questions (a checklist,
  with Ask Now to ask again and, for a question refused, a way to System Settings); turn on
  Latchkey in System Settings (a checklist and one button that opens the pages in turn); and
  Safari's setting; a fifth, adding Latchkey to the AI, followed on 2026-11-01 (FR-627).
  A permission refused or not yet given counts as missing and
  opens setup. The app shall never ask for a permission during use (no notification request when
  posting). Why: the maintainer got "Allow Latchkey to…" questions during use, when the Mac is usually
  unattended. [verified]
- **FR-623a** Ask Now shall ask macOS again whether Latchkey may control each scripted app macOS
  couldn't answer for at that moment (the app wasn't running) and that isn't "never asked",
  opening the app hidden as its script would, so an app turned off since its last answer is
  named as turned off (Mail, allowed while it ran once, was turned off and quit, and
  Ask Now said nothing was off; [ADR 0219](../adr/0219-ask-now-asks-again-about-apps-that-are-closed.md)). [verified]
- **FR-623b** When the app starts within 10 minutes of opening a System Settings page for the
  Owner in setup, and a switch is still off, it shall show the setup window at once, in front,
  and open the page of the next switch without a click. When the Owner chooses Finish Later, or
  every switch is on, no page shall open by itself any more. Why: macOS quits and reopens the app
  to apply Full Disk Access and Screen Recording; on 2026-12-19 the app that came back waited 5
  seconds, opened its window behind System Settings, and opened no page until the Owner found
  Finish Setting Up… in the menu and clicked Open System Settings again
  ([ADR 0242](../adr/0242-setup-goes-on-after-the-restart-macos-asks-for.md)). [verified]
- **FR-624** When macOS's periodic screen question ("continue to allow", about once a month) is due
  for Latchkey and the Owner is at the Mac (the keyboard or pointer used within the last minute, the
  screen unlocked), the app shall take one throwaway screenshot, so that macOS asks then and not
  while the AI uses the Mac unattended; it shall try again at most once an hour while the question
  stays due. Why: macOS 27 still asks this (about monthly), and no app can turn it off. [verified]
- **FR-625** When a call fails because a macOS permission is missing (refused, never asked,
  or taken back after setup), the AI's answer shall name the permission and where the Mac's
  owner turns it on; and a call shall never run a script whose app macOS hasn't asked about
  yet, since that would raise macOS's question during use. Covers Automation of Notes,
  Messages, Mail, and Safari; Full Disk Access for Notes, Messages, Mail, Files, and Shell
  (macOS's "operation not permitted"); Contacts for names in Messages; a screenshot macOS
  refuses while Screen Recording is on; and Local Network for a Shell command that can't reach
  a device nearby. An app that isn't open is opened hidden to be looked at, as its script
  would open it anyway. Why: an audit on 2026-10-31 found these answered with
  a 25-second timeout, a raw error, or a silently empty result. [verified]
- **FR-626** While the app runs, it shall look every minute (Local Network every ten minutes),
  and after any call that fails, at every permission and setting setup asks for. When one that
  was on is found off, the app shall post one macOS notification naming it and what it is
  needed for (several found together share one notification); a click on it shall open setup.
  It shall be told once per loss, and again only after it was on again; the menu bar icon shall
  show its mark while anything is missing. It shall never ask a question or open an app to
  look (a closed app is looked at when it next runs or is used). Notifications itself and
  macOS's direct screen access question are not told: a notice can't arrive without the first,
  and macOS doesn't take back the second. Why: the maintainer asked (2026-10-31) to be told when a
  permission or setting goes missing; until now a lost permission showed only at the next
  start or in the AI's answers. [verified]
- **FR-627** The setup shall end with a fifth step, "Connect your AI": a button that opens the
  relay's account page, which says how to add Latchkey to an AI service (FR-659), this relay's
  connector address with a Copy button, and written steps that fit any AI service. The step shall be
  done while an AI app that isn't a program on a computer (one approval, FR-190) has access to the
  Owner's account, missing while the Mac is connected and none has (never added, or removed later),
  and not known while the Mac isn't connected. Like any missing step, it shows the menu bar icon's
  mark (FR-626) until it is done, and opens setup at start when the list of approvals arrives within
  the wait of FR-621; it ticks itself off when the approval arrives. A program on a computer doesn't
  count: the step is about reaching the Mac from anywhere. Why: decided 2026-11-01 wanted the step
  to nag "until it sees claude has connected", with instructions and a way by hand in case the
  button doesn't work; pasting the address was the one step setup didn't follow up. [verified]
- **FR-628** While the step of FR-627 is missing, the Settings window's list of AI apps with
  access shall offer the same button, steps, address, and Copy button. [verified]
- **FR-622** After every install, the installer shall check the running app and fail when the
  setup window is open on a Mac whose setup is finished, keep-awake isn't what the app wants, or
  the keep-awake helper running isn't the one just installed. [verified]

### Latchkey's log for the AI (decided 2026-11-03)
Why: asked to find out why something in Latchkey wasn't working, the AI couldn't read Latchkey's
log: macOS's `log` command refuses to run inside Shell's sandbox, and the activity log is
encrypted (decided 2026-11-03: "yes, recent lines").
- **FR-662** The Mac shall offer the AI a read-only tool that returns Latchkey's own recent log
  lines, whatever each capability's level, while the Mac is connected and not paused. [verified]
- **FR-663** The tool shall return only the app's own events (FR-633) whose line went to macOS's
  log in public (FR-620): never an event kept out of macOS's log (the relay's address, the device
  ID, file names, Left Behind entries, a queued email's recipients and subject), never the AI's
  own tool calls, their arguments, or their results, and never an event recorded before the Mac
  could tell which of its lines were public. (Security review 2026-11-03: the queued email's
  outcome went to macOS's log in public; it now goes there private, and so never to the AI.) [verified]
- **FR-664** When the AI asks, the tool shall return the newest lines, newest last, 200 unless
  the AI asks for another number up to 1000, optionally of one kind of event only; each line
  shall give the time in the Mac's time zone, the kind, whether it was an error, and the text,
  and the answer shall say which version of Latchkey answered and leave out the oldest lines,
  saying how many, when they wouldn't fit in one answer. [verified]
- **FR-665** When the activity log can't be opened or read, the tool shall return this launch's
  lines from memory instead and say so. [verified]

### Audit trail without gaps (decided 2026-10-27)
Why: on 2026-10-27 an audit found the Mac's diagnostic lines discarded by macOS within hours,
the relay's output holding nothing but request noise, and the relay's audit deleted after 30
days; nothing checked that the two sides agree.
- **FR-630** The relay shall keep its audit of tool calls and its event record (FR-631) until
  the account is deleted. No entry shall be deleted by age. [verified]
- **FR-631** The relay shall record, with time, account, and Mac where they apply, and never
  content, tokens, codes, or keys: each Mac connection and its end (close code and reason, and
  the goodbye reason when the Mac said one); each change of the Mac's keep-awake state; each
  sign-in attempt and its outcome (passkey, emailed code, recovery link); each AI app
  approved, refused, or removed; each pairing and unpairing; and each request it refused or
  failed (rejected token, rate limit, malformed request, internal error) with the reason. [verified]
- **FR-632** Every tool call shall carry an id that is unique for all time, made by the relay,
  stored in the relay's audit and in the Mac's activity log entry for that call. [verified]
- **FR-633** The Mac's activity log (FR-026, FR-610 to FR-615) shall also hold the app's own
  events: start and quit, the relay connection (connects, closes, retries, network changes),
  keep-awake decisions and whether they took effect, the helper's failures, sleep, wake, and
  shutdown, permission requests and changes, setup decisions, pause and resume, pairing changes,
  and errors. They are kept, encrypted, and chained like the AI's actions, shown in the Activity
  window (with a filter for events or actions), and exported with them. The lines in macOS's own
  log (FR-620) stay as well. [verified]
- **FR-634** The Mac app shall compare its log with the relay's audit of this Mac, by call id:
  every call the relay sent to the Mac must be in the Mac's log, and every call in the Mac's log
  must be in the relay's audit. It shall do this after each connection to the relay and when
  the Owner asks in the Activity window, record the result as an event naming every call
  missing on either side, and show a warning in the Activity window while any is missing.
  Calls from before call ids existed, and calls still running on the Mac, are left out and counted. [verified]
- **FR-634b** When a machine that announced checkpoints sends one after its audit check, naming
  the relay row it verified last and its own log's newest entry, the relay shall keep it if
  that row is in the machine's chain with that hash, refuse it otherwise, answer which, and
  return the last one it kept in every later audit page to that machine. [verified]
- **FR-634c** The relay shall record each checkpoint in its event record (FR-631): saved or
  refused, the relay row and machine entry it names, the machines' and the relay's clocks
  when they differ by more than a minute, and the machine's log going back to an earlier entry
  than the last checkpoint named. [verified]
- **FR-634d** A machine that sends checkpoints shall check each audit page from its own record
  of the last checkpoint: relay rows after it follow on one by one with the right hashes, the
  checkpoint's own row is unchanged, and no row at or before it started after it was made; it
  shall report any break as its audit check's result and send no checkpoint past it.
  [verified]
- **FR-635** The relay's own output shall carry the events of FR-631 as readable lines, and not
  a line per request. [verified]
- **FR-636** For every kind of event in FR-631 and FR-633 a test shall show that it is recorded,
  and a test shall show that no log, on the relay or the Mac, deletes entries by age. The
  installer shall fail when the Mac's comparison (FR-634) reports anything missing. [verified]
- **FR-637** The relay shall send with each call the name of the AI app that made it (as it
  records it in its audit), and the Mac's activity log shall store and show it for that call
  (decided 2026-10-27: the audit found no way to tell on the Mac which app did what). [verified]
- **FR-637a** Every tool the relay lists shall ask the AI for `caller`, its own words for who is
  calling (the AI app, the computer if it knows it, the task); the relay shall remove it from
  the arguments before a machine gets them, and shall run a call without it all the same; no tool
  a machine offers shall define a `caller` of its own
  (decided 2026-12-10, [ADR 0238](../adr/0238-claude-says-who-is-calling-in-every-call.md)). [verified]
- **FR-637b** The relay shall send with each call, and keep in its trace of the call, where it came
  from: the caller, a mark that is the same for every call of one chat and reveals nothing of the
  app's own id, Claude Code's id of the call, the app's version and User-Agent, and the names of
  the `_meta` keys it sent; each bounded and without control characters, none in the relay's
  database. [verified]
- **FR-637c** A problem report shall hold none of what FR-637b lists. [verified]
- **FR-637d** A machine's activity log shall keep, show and export where each call came from
  (FR-637b), naming the AI's own words for who called, or the app when there are none; on the Mac
  the Owner shall find calls by the caller, the chat or Claude Code's id of the call. [verified]
- **FR-638** When the last comparison (FR-634) reported differences (calls missing on the Mac or
  on the relay, recorded twice on the Mac, or listed twice by the relay) and the Owner chooses
  Accept Differences… in the Activity window and confirms, the Mac app shall append one audit
  event to its chained activity log naming the accepted call ids by kind and side, at most 1,000
  ids of the allowed form (FR-632) per acceptance; it shall never accept differences on its own,
  and never delete or change an entry on either side (decided 2026-12-08, ADR 0235).
  [verified]
- **FR-639** Every later comparison shall read the acceptances back from the log and leave out a
  difference of the kind and side its call id was accepted for, counting it as accepted earlier
  in the event; any other difference still warns, and an id accepted as missing on one side that
  turns up there simply matches. [verified]
- **FR-634e** A machine with a record of the relay's last saved checkpoint shall compare only
  the calls from 10 minutes before the relay saved it, asking the relay from 10 minutes before
  that, and keep a relay row from before the window only when it logged that call inside it;
  without a record it compares everything. [verified]
- **FR-634f** When the Owner accepts a comparison that found the relay's audit not holding
  together (FR-634d), the acceptance shall name the break, and the next check shall start again
  without a checkpoint to hold the relay to; the Activity window's warning and the
  confirmation shall name the break. [verified]

### Full traces in daily files (decided 2026-11-15)

Why: the maintainer wants to run evals over everything that happened anywhere ("for telemetry, can we please
extend so full traces are available everywhere? and can we also ensure they're never wiped e.g.
by migrations? maybe a log file would be safest, separate ones for every day"). Until now the
relay kept no arguments or results, a Linux server cut them to 4,000 and 2,000 characters, and
the Mac's trace lived in one database a migration could rewrite. Formats: `docs/design/contracts/trace-files.md`.

- **FR-680** The Mac app, each Linux server, and the relay shall each keep a full trace of every
  tool call they handle (the arguments as they came, the whole result as the AI got it, images
  included, whether it failed, the duration, the call id, the AI app, and the machine) and of
  their events, in files of one day each (UTC), named by the day. [verified]
- **FR-681** A trace file shall only ever be appended to. No version, upgrade, or migration shall
  rewrite, truncate, rename, or delete one; there is no age limit. The only removals are
  uninstalling (Mac, Linux server) and Delete account on the relay (FR-687). A new format shall
  add lines of a new version and keep reading every version written before; a line that can't
  be read shall be skipped and counted, never cause a change to the file. [verified]
- **FR-682** On the Mac the daily files shall be the activity log (FR-026, FR-610 to FR-616,
  FR-633, FR-634): the Activity window, the menu, the export, the tamper check, and the
  comparison with the relay read them. The first start of this version shall copy every entry of
  the earlier database into the files unchanged (still encrypted, the chain still checking), all
  or nothing, and leave the database's files on disk untouched. [verified]
- **FR-683** The relay shall keep each account's full trace (FR-680), its own `machines` tool and
  calls that never reached a machine included, together with the account's events (FR-631), in a
  folder of the account's own, encrypted with a key derived from its key file (FR-186). This holds
  on every relay, hosted or self-hosted (decided 2026-11-15). [verified]
- **FR-684** While the disk holding the relay's traces has less than 2 GiB free, the relay shall
  write no new trace lines and keep working otherwise; it shall record an event when it stops
  and when it starts again with 2 GiB or more free. It shall never delete traces to make room
  (decided 2026-11-15: "a few screenshots might delete days of traces"). [verified]
- **FR-685** The relay's operator shall be able to export an account's trace with a command
  (`relay trace export <email> <reason>`, optionally from and to a day, recorded as FR-195a says),
  and a signed-in account shall be able to download its own whole trace from its account page.
  [verified]
- **FR-686** Every export (the Mac's Export…, a Linux server's `latchkey activity export`, the
  relay's two) shall write the same line format, so traces from every side can be put together
  and a call's relay line joined to its machine line by the call id. [verified]
- **FR-687** Delete account, by the Owner or by the operator, shall remove the account's traces
  from the relay. [verified]
- **FR-688** The relay's privacy page shall say that the relay keeps the full content of tool
  calls, encrypted, until the account is deleted, and that the account can download it. [verified]
- **FR-689** The Activity window's disk use (FR-610) shall count the daily files. [verified]

### No call missing because the app stopped (bug report follow-up, 2026-11-03)
Why: every install after 2026-11-03 failed its audit check on one `mail_find` that was running
when an install quit the app: a call cut off by a quit never reached the activity log (decided
2026-11-03: "fix everything, properly").
- **FR-666** When the Mac app quits while calls are running, it shall record each in the activity
  log as cut off by the quit, with its call id, tool, arguments, AI app, and start, before it
  quits; and the quit's event shall say how many calls were running. [verified]
- **FR-667** When the Mac app stops without quitting (a crash, a forced quit) while calls are
  running, it shall record each, at its next start and before its first comparison with the
  relay's audit, as ended by the app stopping, with the same details; never a call the log
  already has. [verified]
- **FR-668** When a call is missing on the Mac, the relay's audit shows it didn't end with the
  Mac's answer, and the Mac's own log shows that an app from before FR-666 began to quit while
  the call ran, the comparison (FR-634) shall name it apart as cut off by that quit, not as
  missing. It shall never record an entry for such a call: the log shows only what was recorded
  at the time. [verified]

### Left Behind (decided 2026-10-27)
Why: on 2026-10-25 commands left processes and files on the Mac that nobody listed (spec 004).
- **FR-640** The Activity window shall show Left Behind entries on their own (a choice of the
  Show filter): what Shell commands left (spec 004 FR-323, FR-325), the AI's Safari window closed
  (spec 005 FR-411), and what the AI made through the other tools (FR-641). [verified]
- **FR-641** When the AI creates a file or folder, copies a file, or creates a note, event,
  reminder, or contact, the Mac shall record a Left Behind entry naming it. unverified: the Left Behind line for what the AI made is written in AppModel's private call handler, which no hermetic test reaches (it needs the running app with its relay connection and trace)
- **FR-642** Left Behind entries shall be kept, encrypted, and chained like the other entries,
  and never written to macOS's own log (they name files; FR-620). unverified: no test records a Left Behind entry through the running app's event log and then reads both its trace and macOS's unified log
- **FR-643** The Owner shall be notified only of leftovers nobody meant to leave (spec 004
  FR-325), never of results the AI declared or things it made through the tools.
- Anything Latchkey removes on its own goes to the Trash (decided 2026-10-27). [verified]

### Keep-awake and power
- **FR-030** While keep-awake is on, the Mac shall not sleep, on battery or power, with the lid
  open or closed. unverified: live-only: needs the approved keep-awake helper (a root launch daemon macOS approves in System Settings) on a real Mac with the lid closed on battery
- **FR-031a** While keep-awake is on, the Mac app shall check every minute that macOS's sleep
  setting is still disabled, and when it is not, apply keep-awake again and record it. Why: on
  2026-12-19 a development build's helper restored sleep when its own app quit, and the installed
  app went on reporting "keep-awake on" with sleep enabled, until the next power change. [verified]
- **FR-031** When the power source changes, the Mac app shall re-apply keep-awake and verify that
  it took effect. unverified: live-only: needs the approved keep-awake helper and a real power-source change (the charger plugged in and out)
- **FR-032** When the battery is at or below the low-battery threshold and on battery power, the Mac
  app shall report "low battery" to the relay, turn keep-awake off, and allow sleep. The threshold
  is fixed at 15% and is not user-adjustable. [verified]
- **FR-033** When the thermal state becomes serious or critical while keep-awake is on, the Mac
  app shall report "too hot" to the relay, turn keep-awake off, and allow sleep. [verified]
- **FR-034** When conditions return to normal (charger connected or battery above threshold;
  thermal state nominal or fair), the Mac app shall turn keep-awake back on automatically, unless
  the user turned it off. [verified]
- **FR-035** When the app quits, is uninstalled, or the helper is removed, normal macOS sleep
  behavior shall be restored. unverified: live-only: needs the approved root helper, then quitting the app, uninstalling it or removing the helper and reading pmset -g
- **FR-036** The Mac app shall report battery, power, thermal, and keep-awake state to the relay at
  least once per heartbeat interval and immediately on any change. [verified]
- **FR-036a** When the Mac's state changes several times within a second, the Mac app shall
  report the first change at once and the latest state when the second is over, and shall not
  report again a state that hasn't changed, so a burst of changes can't flood the relay
  (security review, 2026-10-25). [verified]
- **FR-036b** When the Mac's state changes after the app made its hello and before the relay
  welcomed it, the Mac app shall report the new state as soon as the connection is open, not
  with the next heartbeat. [verified]
- **FR-037** The Mac app shall report its IANA time zone in its state, and the relay shall render
  times in offline messages in that time zone, falling back to UTC when unknown. [verified]
- **FR-661** The Mac app shall never keep the Mac from locking itself when idle: no
  display-sleep assertion and no user-activity declaration (decided 2026-11-02). [verified]

### Accounts and sign-in
- **FR-040** The relay shall authenticate the AI using OAuth as required by AI services' connector
  platforms, so that the connector works in every AI app (see contracts/mcp-surface.md). [verified]
- **FR-040a** When a request to `/mcp` carries a bearer token the relay refuses, the relay shall
  answer 401 with `error="invalid_token"` in its challenge (RFC 6750 section 3.1), so that the AI
  refreshes the token instead of reading the 401 as signed out; a request with no token gets the
  challenge without it. [verified]
- **FR-041** The relay shall authenticate Owners with passkeys only. [verified]
- **FR-042** The relay shall offer account recovery by a single-use, expiring code sent by email
  that allows registering a new passkey; a code stops working after 5 wrong attempts. [verified]
- **FR-042a** When 20 wrong codes have been entered for one email address within a day, the
  relay shall refuse every emailed code for that address until the day is over; passkey sign-in
  keeps working (decided 2026-10-24, security scan). [verified]
- **FR-042b** When someone asks to recover an account, the relay shall answer with the same
  words and at the same speed whether or not the address has an account (2026-10-25, security
  review). [verified]
- **FR-043** The relay shall verify the Owner's email address at sign-up with a code sent by email. [verified]
- **FR-043a** The relay shall offer one sign-in page for every journey: the Owner enters an email
  address and continues with a passkey for a known account, or an emailed code and a new passkey
  for a new account or a recovery, without leaving the page. [verified]
- **FR-044** An Owner shall be able to revoke the AI's access and revoke a paired Mac from a web
  account page. [verified]
- **FR-045** An Owner shall be able to delete their account and all data the relay holds about it. [verified]
- **FR-046** Where the relay operator has configured a list of allowed email addresses, the relay
  shall refuse sign-up for any other address; otherwise sign-up is open. [verified]
- **FR-047** When an Owner completes account recovery, the relay shall remove all of the Owner's
  previous passkeys. [verified]
- **FR-047a** When an Owner completes account recovery, the relay shall also remove every AI
  app's access, so each must be approved again (decided 2026-10-24, security scan). [verified]
- **FR-047b** When an Owner creates a passkey with an emailed code (sign-up or recovery), the
  relay shall accept that code's confirmation for one passkey only, and shall end every other
  sign-up or recovery in progress for the account (2026-10-25, security review). [verified]
- **FR-048** The relay shall keep an Owner signed in to its web pages for 30 days, and shall ask
  for the passkey again before deleting the account. [verified]
- **FR-049a** When an AI app asks for access to the Owner's Mac, the relay shall show the
  Owner the consent page and give access only after the Owner allows it there, every time and
  for every client, including one the Owner allowed before and one on the Owner's own computer
  (decided 2026-10-25, security review). [verified]

### Pairing
- **FR-050** The Mac app shall pair with an account through a browser sign-in started from the app,
  without the Owner copying codes or tokens by hand. [verified]
- **FR-051** The Mac app shall store its credential in the macOS Keychain. [verified]
- **FR-052** When a Mac is revoked, the relay shall close its connection and reject its credential. [verified]
- **FR-052a** When a Mac is revoked while it is connecting, the relay shall close that connection
  as revoked as soon as it is established (2026-10-25, security review). [verified]
- **FR-054** When a pairing link reaches the Mac app other than through the app's own sign-in
  window, the app shall connect only after the Owner confirms in a dialog that names the relay and
  the email address of the account the link belongs to, and says that it replaces the current
  pairing if there is one (decided 2026-10-24, security scan). [verified]
- **FR-054a** While the Mac app is handling one such pairing link (looking up its account, asking
  the Owner, or connecting), it shall ignore any further pairing link (security review,
  2026-10-25). [verified]
- **FR-054b** When a pairing link names a relay that isn't reached over an encrypted connection,
  the Mac app shall not use it; development builds alone accept a link to an unencrypted relay
  on the same Mac. The relay address the Owner types in is unaffected (security review,
  2026-10-25). [verified]

### Security emails (decided 2026-11-21)

So that a stolen account or a rogue connector shows up in the Owner's inbox at once.

- **FR-696** When a machine (a Mac, or a Linux server, spec 010) is paired to an account,
  including the same Mac pairing again, the relay shall email the account's Owner, naming the
  kind of machine and its name. [verified]
- **FR-697** When the Owner allows an app on the consent page (FR-049a), the relay shall email
  the Owner, naming the app with its checked host and the host the approval is sent back to, as
  the consent page showed them. Refusing an app, redeeming its code, and refreshing its access
  shall send none. [verified]
- **FR-698** When an account recovery completes, the relay shall email the Owner, saying what
  the recovery removed. [verified]
- **FR-699** Each of these security emails shall say what happened, when (in UTC), and the IP
  address the request came from (as FR-082 determines it, when known), and what to do if it
  wasn't the Owner, with links to the relay's account page (where a machine or an app is
  removed) and to recovery; it shall hold no code, token, or key. The relay shall send it in the
  background after the change is made, so the change never waits for the mail server or fails
  because of it, giving up after 30 seconds; a failure shall be logged. The relay shall send at
  most 10 security emails per account at once, then one more every 6 minutes, and at most 100
  from the whole relay at once, then one every 30 seconds, apart from the sign-in codes'
  allowance; one over a limit is not sent and is logged. Where the relay has no email server,
  none is sent. [verified]
- **FR-699a** Other accounts shall not be able to keep an Owner's security email from being sent
  (security review, 2026-11-21). Each account's first 3 security emails in any 6 hours
  (reserve-covered) shall be paid from a relay-wide allowance of their own, 300 at once, then
  one every 10 seconds, which other emails never use; past it they fall back to the ordinary
  relay-wide allowance, and past both they are not sent. A send a limit refuses shall use none
  of the account's allowance. Of the 16 emails sent at once, 4 places shall be kept for
  reserve-covered ones. An email that finds its places busy shall wait up to 30 seconds for
  one, and its own 30 seconds to send shall start once it has one; at most 256 of each kind
  shall wait, and one more is dropped. Each refusal that isn't the account's own doing shall be
  logged at error level with a fixed message an operator's alarm can match: "security email
  not sent: relay-wide limit reached", "… relay-wide limit for reserved emails reached", "…
  too many waiting to be sent", "… no sending slot in time". [verified]

### Capabilities
- **FR-060** The Mac app shall let the Owner enable and disable each capability. [verified]
- **FR-061** The tool list the AI sees shall contain only tools of enabled capabilities, plus
  `laptop_status`. [verified]
- **FR-062** When the enabled set changes, the Mac app shall send the new tool list to the relay
  and the relay shall notify connected AI sessions that the list changed, where the protocol
  supports it. [verified]
- **FR-062a** The relay shall log each change of an Owner's tool list (the names added and
  removed) and each list a client reads (how many tools), never a description or an argument, so
  a chat without a tool can be told from a list without it. [verified]
- **FR-062b** The relay shall mark every tool list and greeting it sends as private to its Owner
  and stale at once, so nothing between the relay and the AI keeps a list or serves it to
  another Owner. [verified]
- **FR-066** When the Owner turns a capability off or lowers its level, the Mac app shall at once
  stop every running call that the new level no longer allows and answer each with an error
  saying that the Mac's owner turned that capability off, or down, in the app. Calls the new
  level still allows shall keep running, and raising a level shall stop nothing (decided
  2026-10-25). [verified]

### Mac app behavior
- **FR-070** The app shall live in the menu bar. Its menu shall start with whether the AI can
  reach the Mac and, when it can't, why. It shall show keep-awake's state only when keep-awake is
  off for a reason the Owner didn't choose, and then say why (as one clickable line when the
  Owner can fix it). It shall not show the battery: macOS shows it, and the AI sees it in every
  result (decided 2026-10-26). unverified: the menu is the SwiftUI view MenuContent, and no test reads a rendered menu's lines (its parts are tested: ConnectionStatus titles in ReconnectPolicyTests, the icon in MenuTests)
- **FR-071** The app shall offer to start at login. unverified: live-only: registering the login item (SMAppService.mainApp) from a test would add the test app to this Mac's real login items
- **FR-076** On first launch, the app shall be set to start at login; the Owner can turn this off
  in the Settings window (FR-601). unverified: live-only: a first launch of the installed app; registering its login item from a test would change this Mac's real login items
- **FR-076a** A development build shall never be set to start at login: it shall not register at
  its first launch, shall remove its login item at start when an earlier build left one, and its
  Settings shall not offer Start at Login. Why: on 2026-12-19 a Debug build in Xcode's build
  folder, registered by FR-076 weeks earlier, started at login beside the installed app, unpaired
  and with none of its permissions, and its setup was taken for the installed app's having lost
  everything ([ADR 0242](../adr/0242-setup-goes-on-after-the-restart-macos-asks-for.md)). [verified]
- **FR-076b** The setup window's title and the menu's Quit item shall carry the build's own name
  ("Latchkey", or "Latchkey Dev" for a development build), the name macOS shows for it. [verified]
- **FR-077** When the Owner moves the app to the Trash while it runs, the app shall disconnect the
  Mac from the account, restore normal sleep, remove its login and background items and all its
  local data, and quit. When a newer copy replaces it instead (an update), the app shall hand over
  to the new copy without removing anything. [verified]
- **FR-079** While any of its windows is open, the app shall appear in the Dock and the app
  switcher (Cmd-Tab); with no window open it shall live only in the menu bar. unverified: needs the running app's windows and its activation policy; no test opens the app's windows
- **FR-078** On first launch, the app shall offer to move itself into the Applications folder,
  and shall show a setup window listing the remaining steps (approve keep-awake, connect to an
  account) until they are done. unverified: the move offer's rule is tested (InstallationTests offersToMoveOnlyOutsideApplications); showing the setup window on a first launch until its steps are done needs a first launch of the running app
- **FR-205** When the app starts and every setup step is already done, it shall open no window
  and shall appear only in the menu bar (not in the Dock or the app switcher). It shall show the
  setup window at start only while a step is really unfinished. [verified]
- **FR-206** While the Mac is paired, the app shall never stop trying to connect (decided
  2026-10-31: "it should never do that"). When another connection of this Mac replaced it, it
  shall try again after 30 seconds; when the relay refuses its sign-in or its version, it shall
  keep showing that and try again every 5 minutes, and at once on wake or a network change. Only
  a Mac removed from the account (its key deleted) stops. The app shall send nothing but its
  sign-in until the relay has welcomed it. Why: on 2026-10-31 a second copy took over the
  connection and quit, and the real app, told it was replaced, stopped for good; and every start
  was refused once, because a state update went out during the sign-in. [verified]
- **FR-207** Only one copy of the app shall run. A copy started while another runs shall wait up
  to 10 seconds for the other to quit (an update handing over) and otherwise quit at once,
  before connecting, changing keep-awake, or anything else. Why: the second copy of 2026-10-31,
  started by another program, ran under that program's permissions and opened setup as if they
  were missing. [verified]
- **FR-600** The menu bar icon shall show the Mac's state by its shape alone, never by color
  (decided 2026-10-26): a solid key while the AI can reach the Mac; a key with a line through it
  while it can't (offline, connecting, not paired, or refused by the relay); a small pause mark
  beside the key while paused (FR-602); a small "!" beside the key while a setup step is
  unfinished; and a small dot beside the key while a request from the AI runs (spec 002
  FR-132). Only one mark shows at a time, in that order of precedence. Its spoken description
  shall say the same in words. [verified]
- **FR-601** Settings the Owner changes rarely shall be in a Settings window (opened from the
  menu with "Settings…" and Command-comma), not in the menu (decided 2026-10-26): what the AI can
  do (each capability's level), the macOS permissions (FR-606), the AI apps with access
  (FR-190), the connection (the
  relay's address, Disconnect This Mac), and starting at login. Changes there take effect at
  once. The menu keeps the status, Keep Mac Awake, Pause, recent activity, Settings, and Quit. unverified: the Settings window is a SwiftUI scene; its panes and Command-comma are checked by looking at the running app
- **FR-602** The menu shall have a "Pause Your AI’s Access" item (decided 2026-10-26). While paused,
  every request from the AI shall be answered at once with an error saying the Mac's owner
  paused Latchkey on this Mac; capability levels, the pairing, and keep-awake stay as they are;
  the menu's first line says the Mac is paused; and the item reads "Resume Your AI’s Access". [verified]
- **FR-603** When the Owner pauses, the Mac app shall at once stop every running request and
  every running shell command, answering each request with the same error as FR-602. [verified]
- **FR-604** Pausing shall last until the Owner resumes, including across quitting, restarts,
  and updates. [verified]
- **FR-605** Disconnect This Mac shall ask for confirmation first, with the destructive button
  not the default, since it can only be undone by pairing again. [verified]
- **FR-606** The Settings window shall list every macOS permission Latchkey uses (keep-awake in
  the background, Full Disk Access, Notifications, control of Notes, Messages, Mail, and Safari,
  Contacts, Calendars, Reminders, Location, Local Network, Safari's JavaScript setting, Screen
  Recording, macOS's direct screen access question, Accessibility) at any time, not only while
  setup is unfinished (decided 2026-10-26). Each shows whether it is allowed or missing (or still
  being checked), with a button that does what the setup step does. Changes made in System
  Settings show within a second while the window is open. (Amended 2026-10-31: every permission
  is needed whatever the levels, FR-623.) [verified]
- **FR-072** The app shall update itself through updates signed with Latchkey's own update key,
  without needing Apple's Developer ID (decided 2026-11-23: "yes, implement sparkle"; it had waited
  for a Developer ID since 2026-11-09). A build without the key falls back to FR-669. [verified]
- **FR-072a** When a newer release is published, the app shall download it in the background
  without showing anything (Constitution IV). It shall look for one every hour (decided 2026-11-23:
  hourly, Sparkle's shortest interval, while he is the main user; daily before others use it). [verified]
- **FR-072b** The app shall install a downloaded update only while it is idle: no tool call and no
  command of the AI's running, and none started or ended for 10 minutes (decided 2026-11-22, the install script's rule;
  commands 2026-12-29: "Wait for the command"), and no page script going on as a task (FR-463d);
  then it quits, is replaced, and starts again by itself. [verified]
- **FR-072c** Every Mac release shall be built, signed with the Owner's development certificate
  (so the installed app keeps its permissions and pairing) and with the update key, and published
  from the developer's Mac (`script/release`), with the disk image (FR-670), the update archive, and the update feed, which lists only
  the newest release. unverified: done by macos/scripts/release.sh after every merge that changed the app; the evidence is each published release, not a test (scripts/tests/appcast_test.sh checks that the feed lists only the newest release)
- **FR-072d** Each release's build number shall grow with its release number, so an installed
  copy always sees a newer release as newer. [verified]
- **FR-072e** When an update the app installed by itself (FR-072b) doesn't work on this Mac, the version before
  it shall come back by itself, tell the Owner in one notification, and not install that release again; the next
  release is installed as usual. An update doesn't work when the new version stops each of the 3 times it is started again,
  or runs for 3 minutes without the relay taking its connection while the relay answers this Mac (maintainer 2026-12-27:
  "Mac 1", as FR-1026 on a server). [verified]
- **FR-072f** Without network, or while the relay takes no connection from this Mac, a new version shall stay. An app the Owner quit, moved
  to the Trash, replaced or uninstalled shall not be started or put back. Only a complete Latchkey
  signed by the same team shall be put back, in one step. When an update isn't installed after all, the app shall be
  running again within 3 minutes. [verified]
- **FR-072g** When the Owner chooses to install an update, the app shall install it once no call, command or page
  script of the AI's runs, without the 10 quiet minutes of FR-072b, and say in the menu and in Settings that it waits
  (maintainer 2026-12-30, ADR 0288). [verified]
- **FR-072h** While an update that the app downloaded by itself waits for idle time (FR-072b), the menu and Settings
  shall offer to install it now (as FR-072g) in place of Check for Updates; while the app looks for an update or downloads one by
  itself, they shall say that it checks. Check for Updates shall be offered only when it starts a check or shows the one
  under way (problem found 2026-12-30: chosen while an update waited, it did nothing). [verified]
- **FR-669** While the app has no signed updates, it shall check once a day whether a newer
  release of the Mac app is published and, when one is, offer to download it from the menu and
  from Settings; installing stays the Owner's (decided 2026-11-09). The check sends no account,
  cookie, or anything about the Mac but the app's version. [verified]
- **FR-670** Every installed release shall also be published as the public download, a disk
  image without the hosted relay's address or any other private value of the deployment, at a
  link that always gives the newest one (decided 2026-11-09: published although its signature
  names the signer and the team). unverified: done by macos/scripts/publish.sh in a release, which refuses an image holding a private value; it needs the deployment's private files and a release, so no test runs it
- **FR-671** The line of the Mac's state (FR-065) shall say whether the Mac is locked or
  unlocked, and the relay shall hear of a lock or unlock at once, so the next answer says which
  (decided 2026-11-15: an agent could only guess the Mac was locked, from a page that came back
  signed out). [verified]
- **FR-672** The Mac's activity log shall hold an event each time the Mac is locked or unlocked
  (FR-633), so the AI can read from Latchkey's log when it happened (decided 2026-11-15). [verified]
- **FR-673** The Mac shall read its lid with every state it sends the relay and keep an event in
  its activity log each time the lid closes or opens; the line of the Mac's state (FR-065) shall
  say "lid closed" while it is, and a problem report's machine shall say "closed" or "open"
  (2026-11-29: Safari stopped answering with the lid closed while the Mac was kept awake and
  unlocked, and the line said only "unlocked"). [verified]
- **FR-074** A development or test build of the app shall be a different app from the installed
  one in macOS's eyes: it shall not share the installed app's settings, stored pairing and keys,
  privacy permissions, or keep-awake helper, and shall not receive the installed app's links
  (decided 2026-10-25). [verified]
- **FR-073** All privileged operations shall go through Apple-supported mechanisms with standard
  system approval prompts. [verified]

### Platform
- **FR-075** The Mac app shall support the current and previous major macOS release, on Apple
  silicon Macs only. [verified]

### Self-hosting
- **FR-080** The relay shall run as one container with one data file, configured by environment
  variables, with no other required services except an SMTP server for email. [verified]
- **FR-081** The Mac app shall let the Owner choose a custom relay URL. [verified]
- **FR-082** The relay shall take a client's address from a proxy's forwarded-for header only when
  the proxy is on the same machine, or at an address the operator has listed as a trusted proxy
  (decided 2026-10-24, security scan). [verified]

### Limits that keep the relay standing (2026-10-25, security review)
- **FR-090** When an AI session has received no request for 30 minutes, the relay shall end
  it. The relay shall keep at most 64 sessions per Owner, ending the oldest to make room, and
  shall keep nothing in memory for the AI's sessions once the Owner's account is deleted or
  the AI's access is removed. [verified]
- **FR-091** When a connected Mac sends messages faster than 60 at once and 5 per second after
  that (answers the relay is waiting for not counted), or a tool list of more than 256 tools or
  512 KiB, the relay shall close the connection as a protocol violation. [verified]
- **FR-091a** When a machine offers a tool that breaks a rule of the protocol, the relay shall leave out that
  tool, name it with the reason in its log, and keep the machine connected with its other tools
  ([ADR 0262](../adr/0262-the-relay-leaves-out-a-tool-that-breaks-a-rule.md)). [verified]
- **FR-092** When a Mac connects, the relay shall verify its signature before it processes
  anything else the Mac sent. [verified]
- **FR-093** When a request from the AI is cancelled or its client goes away, the Mac's
  connection shall stay up. [verified]
- **FR-093a** When a client stops a running call, the relay shall tell the machine to cancel it at
  once; in the protocol without sessions, closing the request is how a client stops a call.
  [verified]
- **FR-094** When a client takes longer than 30 seconds to send a request's body (2 minutes for
  a request to the connector URL, which may carry a file), the relay shall stop waiting for it.
  Answers that take long, and the Mac's connection, are not affected. [verified]
- **FR-095** The relay shall keep an AI app's published description (its metadata
  document) for at least 5 minutes and at most a day before fetching it again; when a new fetch
  fails, it shall keep using the last good copy for up to 7 days and shall not fetch that address
  again for 5 minutes; it shall keep at most 1,000 descriptions of clients that hold no access,
  deleting those unused for a day; and it shall never tell a client or browser why a fetch
  failed. [verified]
- **FR-096** When one sign-in code from the AI is presented more than once, even at the same
  moment, the relay shall give access for it at most once and shall end the access it gave. [verified]
- **FR-097** When the relay sends the Owner's browser back to an AI app, with a code or
  with an error, it shall say which relay the answer comes from, and shall announce that it
  does so (RFC 9207). [verified]
- **FR-098** The relay shall remove every kind of bracket, in any script, from a client's name
  before showing it, so a name can't imitate the checked host that is shown after it in
  parentheses. [verified]
- **FR-099** While 10,000 passkey sign-ins are in progress, the relay shall answer a further one
  with "Too many sign-ins are in progress right now. Try again in a minute." instead of holding
  more in memory. [verified]

### Which AI services can connect, and the relay's own keys (decided 2026-10-25, changed 2026-12-26)
- **FR-180** The relay shall accept a client that asks for access only when the address the
  client identifies itself with is on a host in the operator's list of allowed client hosts.
  The list holds exact host names (no wildcards, compared in lowercase ASCII form) and allows
  any host unless the operator sets it, as does the single value `*`. [verified]
- **FR-181** While the list is not `*`, the relay shall accept a client's published description
  only when every address it may send the Owner's browser back to is on an allowed host or on
  the Owner's own computer (a loopback address, as programs on a computer use). [verified]
- **FR-182** While the list is not `*`, the relay shall not register clients on request: it
  shall answer a registration with an error that says so, and shall not announce a registration
  address. It shall keep announcing the two signals that make the AI identify itself by a
  published description. [verified]
- **FR-183** When the relay refuses a client under FR-180 to FR-182, it shall do so before making
  any request to that client's host, shall answer with an OAuth error that names the allowed
  hosts in words, and shall not send the Owner's browser to the refused client. [verified]
- **FR-184** When the relay starts, and once a day after that, it shall delete every stored
  client the list no longer allows, with all its codes and tokens; until then it shall refuse
  any use of them. [verified]
- **FR-185** If the list of allowed client hosts is not valid (an entry that is not a host name,
  `*` mixed with other entries, or only separators), then the relay shall refuse to start and
  say why. [verified]
- **FR-185a** The Owner shall be able to choose on their account page who can connect: any AI service
  they allow (the default), or only the ones they pick: templates for AI services whose company
  publishes the addresses its connectors call from (Anthropic and OpenAI), and up to 100 IP
  addresses or ranges of their own (decided 2026-12-26: "you can choose from templates, or create
  custom IP addresses/ranges"). A choice that allows nobody, or an entry that is not an address or a
  range, shall change nothing and say why. [verified]
- **FR-185b** While the Owner limits who can connect, the relay shall refuse every MCP request that comes
  from another address, whatever its token, saying in words that the Owner limited it and where to
  change it, and shall list the refusal in the Owner's activity without the address. A setting that
  cannot be read shall let nobody in. [verified]
- **FR-185c** The relay shall use the addresses a template's company publishes in a file as they are
  now: fetched when an Owner picks it, at start and once a day, only while an account uses it. When the
  file cannot be fetched, lists nothing or lists an implausibly wide range, the relay shall keep the
  addresses it had, at first the copy built in. [verified]
- **FR-186** The relay shall keep its own signing keys in its database only in encrypted and
  tamper-evident form, under a key kept in a separate file (the key file) that is not part of
  the database. The stored form shall carry a version, so the method can change later. [verified]
- **FR-187** When the relay starts and has no key file and no encrypted keys, it shall create
  the key file, readable by the relay's own user only, never replacing an existing file, and
  shall log that it did (never the key). If the key file can be read by other users, or is not
  the right size, then the relay shall refuse to start and say why. [verified]
- **FR-188** When the relay starts with signing keys stored unencrypted by an earlier version,
  it shall encrypt them all in one step: each new value is read back and compared before it
  replaces the old one, and if any step fails nothing is changed. Access given to the AI before
  the change shall keep working after it. [verified]
- **FR-189** If encrypted keys exist and the key file is missing, unreadable, or does not open
  every one of them, then the relay shall refuse to start, and say what happened and the two
  ways out: put the key file back, or delete the stored keys with an explicit operator command.
  That command shall sign everyone out and end the AI's access, and shall keep accounts,
  passkeys, and paired Macs. The relay shall never delete its keys by itself, and shall never
  put key material in a log or an error. [verified]

### Apps with access, shown on the Mac (decided 2026-10-25)
- **FR-190** While the Mac is connected to a relay that reports them, the Mac app's Settings
  window (FR-601; the menu until 2026-10-26) shall show
  the AI apps that have access to the Owner's Mac: for each approval the Owner gave that
  still works, the app's name and the checked host as the consent page showed them, where the
  approval was sent back to, when it was given, and when it was last used. The relay shall
  report them only to an app that said it understands the report. [verified]
- **FR-191** When the Owner removes one app in the Mac app, that app shall lose its access at
  once (its sign-in codes and tokens stop working and its open sessions are closed) while every
  other approval keeps working; the Mac app shall log the removal and report a failure when the
  relay hasn't confirmed it within 5 seconds. The relay's account page shall offer the same
  removal of one app. A request naming an approval of another account, or one that doesn't
  exist, shall change nothing. [verified]
- **FR-192** When access is given or removed anywhere (a new approval, a removal on the Mac or
  the account page, a recovery, a client giving up its own access, a token found reused, an
  approval found expired), the relay shall send the Mac app the full current list. The relay
  shall record when an approval was last used at most once a minute per approval, and a newer
  last-used time alone shall send nothing. [verified]

### Terms and privacy policy (decided 2026-10-25)
- **FR-193** Where the person running a relay has set their name and a contact email address,
  the relay shall publish terms of service and a privacy policy, link both from every page it
  shows, say "By continuing, you agree to the Terms and the Privacy Policy" where an account is
  created, and announce both documents to AI apps. Where they aren't set, the relay shall
  publish neither document and show no links. The relay shall refuse to start when only one of
  the two is set or the contact isn't an email address. [verified]
- **FR-194** The privacy policy shall name every kind of data the relay stores, how long it is
  kept, and what the relay never stores; each document shall show the date it took effect; and
  everything about the person running the relay shall come from their settings, never from the
  software. [verified]
- **FR-194b** The privacy policy shall speak of the AI service the Owner connects without naming one,
  and shall say that its company's own terms apply and that the relay's operator can limit
  which services may ask for access (FR-180) (decided 2026-12-26: "it should be usable in any AI service
  the user chooses"). [verified]

### Dealing with abuse (decided 2026-10-25)
- **FR-195** The person running a relay shall be able, on the relay's own server, to list the
  accounts (without secrets), suspend an account with a reason, lift a suspension, delete an
  account (with the same effect as the Owner's Delete account), and block or unblock an email
  address and list the blocked ones. Each command shall say in one line what it did, shall
  report failure to the program that ran it, and shall be recorded with who ran it, what it did,
  and when. [verified]
- **FR-195a** Every operator command that reads an account's content (today `relay trace export`)
  shall require a reason and, before it writes out any of that content, shall record in the same
  operator log (FR-195, FR-199) who ran it, what it read (the command and the days), when, the
  account it was about, and the reason. When the record can't be written, the command shall
  export nothing and report failure (decided 2026-11-30). [verified]
- **FR-196** When an account is suspended, the relay shall end every browser sign-in of the
  account, refuse sign-in and recovery for it with a plain message (naming the contact address
  when one is set), remove every AI app's access and refuse the connector, and close the
  Mac's connection and refuse new ones without making the Mac app forget its pairing. Nothing
  else shall be deleted. When the suspension is lifted, the Owner shall be able to sign in again
  and approve the AI again. [verified]
- **FR-204** When the relay refuses or closes the Mac's connection because its account is
  suspended, the Mac app shall say that the account is suspended on the relay and that the
  relay's operator is the one to contact (it shall not ask the Owner to sign in again), keep its
  pairing, and try to connect again every 5 minutes, and at once when the Mac wakes or its
  network changes, so that it reconnects by itself once the suspension is lifted. Any other
  failed authentication behaves as before (decided 2026-10-25). [verified]
- **FR-197** When an email address is blocked, the relay shall refuse sign-up and sign-in for
  it, and shall suspend its account if it has one. [verified]
- **FR-198** While the relay is running, a suspension, block, or deletion made by its operator
  shall take effect on every new request at once, and on connections that are already open (the
  Mac's, and the AI's open sessions) within 5 seconds. [verified]
- **FR-199** The relay shall delete the record of an operator's action after one year. [verified]

### Seeing what the running relay uses (decided 2026-11-29)
- **FR-218** While it runs, the relay shall write one line to its log every hour with the CPU
  time it used in that hour (also as a share of one core), its CPU time in all, its number of
  goroutines, its memory, and how many machines are connected. [verified]
- **FR-219** The person running a relay shall be able, on the relay's own server, to take a CPU
  profile, a heap profile, or every goroutine's stack from the running relay with a command of
  the relay; only the relay's own user on that server can reach them, and nothing on the relay's
  public port serves them. [verified]
- **FR-220** For each connection a machine opens, the relay shall log, for the machine's account
  once it is known, when the request arrived and how many milliseconds after that it was
  upgraded, the challenge went out, the hello came, the hello was verified, the machine's state
  was stored, the welcome went out and the connection was registered (and whether it replaced an
  older one), or how far a handshake that didn't finish got and how it ended. On 2026-11-29 the
  Mac gave up on handshakes after about 12 s while the relay registered the same connections
  25 to 35 s after they started, and nothing said where the time went. [verified]

### The relay's web pages (decided 2026-11-01)

The pages do six jobs: sign in (FR-043a), approve (an AI app FR-049a, a Mac FR-050, a Linux
server spec 010 FR-1022), look after machines and the AI's access (FR-044), see what happened
(FR-022), and the account itself (FR-045). The maintainer found the account page's top cut off and the code
field misdrawn after pairing a server (2026-11-01); these requirements give the pages one design.

- **FR-650** Every relay page shall work from 320 CSS pixels wide upward without the page
  scrolling sideways, and shall let the whole page be scrolled to, its top included, however
  tall it is (WCAG 2.2 Reflow). [verified]
- **FR-651** The account page shall show, in order: what just happened, if anything; Machines;
  Add a machine; Your AI; Recent activity (the last 10 entries, with a link to the activity page);
  and Account. [verified]
- **FR-652** The activity page shall show the account's tool calls and account events in one
  list, newest first, 50 at a time, with a link to older entries until the first, never skipping
  or repeating one. [verified]
- **FR-653** The account events in the Owner's activity shall be: sign-ins (refused ones for the
  account too), sign-up, recovery, AI apps allowed, not allowed, and removed, and machines
  connected and removed. Connection changes, keep-awake changes, and refused requests stay in the
  operator's record (FR-631) only. [verified]
- **FR-654** Add a machine shall say how to connect a Mac (Connect in the app, with a link to how
  to get it) and give a Linux server's install command filled in with this relay's address, with
  a button that copies it. [verified]
- **FR-655** The Your AI part of the account page shall always show the connector address, with a
  button that copies it. [verified]
- **FR-656** When the Owner connects a machine with its code, the relay shall show the account
  page with a confirmation naming the machine at the top and that machine marked in the list. [verified]
- **FR-657** The pages shall show times in the viewer's own time zone when the browser runs the
  page's script, and in UTC otherwise. [verified]
- **FR-658** Pages that apply to every kind of machine (home, an AI app's consent) shall speak of
  machines, not only of a Mac. [verified]
- **FR-659** The Your AI part of the account page shall offer, under Connect your AI, written steps
  that fit any AI service (find where it adds a custom connector or MCP server, paste the address of
  FR-655, sign in with the passkey, Allow), then one closed entry for each service whose steps are
  known, none put before another; where a service has a documented install link, its entry shall
  have a button that opens the service's add-connector dialog with the name Latchkey and that
  address filled in, and the way by hand. Why: decided 2026-11-01; copying an address into a
  settings page was the step people get wrong. [verified]
- **FR-660** While a machine is connected to the account and no approval exists for an AI app that
  isn't a program on a computer, whichever service it is, the account page shall start with
  connecting an AI as the next step, with the same steps (the Your AI part then points to it rather
  than repeating them); once one exists, it shall not. With no machine yet, connecting one comes
  first. Why: the maintainer wanted the step to nag until the AI has connected (2026-11-01).
  [verified]

### Feedback from the AI (decided 2026-11-16)

Why: an agent gave up on a web page while the Mac was locked and nobody heard why until the
maintainer pasted its report into another session. decided: "whenever an agent tries to use latchkey
and is in any way unsuccessful, they should file a feedback that goes somewhere where [Claude] can
investigate". Every issue found this way also becomes a regression case (CLAUDE.md).

- **FR-690** (amended 2026-11-23 by spec 014 FR-1401: only while the Owner shares problem reports.) While any machine is paired, the relay shall offer the AI a tool of its own,
  `feedback`, which takes a short summary and the details of what was tried (tools, arguments,
  answers) and, optionally, the machine it was about. When to file one: FR-1405. [verified]
- **FR-694** No one shall be notified of a report (decided 2026-11-16: "No notification"); reports
  are read when someone investigates. [verified]
- **FR-695** (amended 2026-11-23 by spec 014 FR-1405: the `feedback` tool's description says it
  instead, and only while the Owner shares reports.) The relay's server instructions to the AI shall say that `feedback` exists and when
  to use it. [verified]

## Success criteria

Measurable, technology-free. Each one has a test.

- **SC-01** From a fresh Mac and a new account with an AI service, setup takes under 5 minutes and under 10
  user actions, with no router or Terminal steps. unverified: success criterion measured by hand: setup timed and counted on a fresh Mac with a new account with an AI service
- **SC-02** With the Mac online, `battery_status` called from the AI on a phone returns in under
  3 seconds end to end, 95% of the time. unverified: success criterion measured by hand: battery_status timed from the AI's phone app through the hosted relay
- **SC-03** With the Mac shut down, any tool call returns the offline answer in under 1 second at
  the relay, 99% of the time. [verified]
- **SC-04** With the Mac frozen or its network silently cut, the relay reports it offline within
  45 seconds. [verified]
- **SC-05** After network loss and recovery, the Mac is reachable again within 10 seconds of the
  network returning. [verified]
- **SC-06** (Checked in normal use, no dedicated test run; decided 2026-10-20.) With the lid closed on battery, the Mac stays reachable for 8 hours, including 3
  charger plug and unplug cycles, until the low-battery threshold. unverified: success criterion checked in normal use (decided 2026-10-20): 8 hours with the lid closed on battery, with charger cycles
- **SC-07** After the Mac has been offline 7 days, the AI connector still works for
  `laptop_status` without signing in again. [verified]
- **SC-08** A disabled capability's tools never appear in the AI's tool list. [verified]
- **SC-09** Uninstalling the app restores default sleep behavior with no leftover background items. unverified: live-only: uninstalling the installed app, then checking pmset -g and the login items (the local data part is InstallationTests removesLocalData)

## Edge cases

- The Mac reconnects while a call that timed out is still running: the late result is discarded.
- Two connections for the same Mac (for example after a network flap): the newest wins, the older
  is closed.
- The Mac is asleep but its connection has not closed yet: covered by FR-012.
- The relay restarts: Macs reconnect (FR-004); calls in flight fail with a clear error.
- Clock skew between Mac and relay: the relay's clock is authoritative for all timestamps.
- Recovery email is intercepted: links are single-use, short-lived, and recovery is announced to
  the account email and in the Mac app.
- Someone floods an account with approvals or pairings: the first 10 security emails reach the
  Owner, so the flood itself shows; the rest are logged (FR-699).
- The relay restarts while a security email is being sent: it waits for it, up to its shutdown
  limit of 10 seconds.
- The Owner revokes the Mac while a call is in flight: the call fails with "Mac disconnected".
- The Owner turns a capability off or down while one of its calls is in flight: the call is
  stopped and answered with the reason (FR-066). A change it had already made stays made.

## Withdrawn requirements (record)

Not current behavior; kept so the IDs and their reasons stay findable.

- FR-021: *Withdrawn 2026-10-22: no status tool; the Mac's state is context in tool
  results (FR-065).*
- FR-038: Withdrawn (2026-11-02): keeping the session unlocked behind a closed lid got
  around the Mac's idle lock (decided: Latchkey never does, lid open or closed).
- FR-039: Withdrawn with FR-038.
- FR-049: *Superseded 2026-10-25 by FR-049a (maintainer's decision): approvals are no longer remembered.* When
  an Owner has approved an AI app once, the relay shall not ask again for the same client
  and scopes.
- FR-053: (withdrawn 2026-11-01 by spec 010 FR-1001: pairing another machine adds it; the same Mac pairing again replaces only its own earlier pairing) When an Owner pairs a Mac while another Mac is paired, the relay shall name the
  current Mac, ask the Owner to confirm the replacement, and on confirmation revoke the current Mac.
- FR-064: *Withdrawn 2026-10-22 with FR-063.*
- FR-063: *Withdrawn 2026-10-22: the "System info" capability and `battery_status` are
  removed; the first real capability is Notes and Messages (spec 002).*
- FR-691: (withdrawn 2026-11-23, replaced by spec 014: the relay keeps no readable report,
  and reports go only to the developer's intake, for users who chose to share them.) The relay shall answer `feedback` itself, whether or not any machine is online, and
  keep each report (its time, the AI app's name, the machine named, the summary, and the
  details) with its text sealed under the relay's key file (FR-186), until the account is
  deleted.
- FR-692: (withdrawn 2026-11-23, replaced by spec 014: the relay keeps no readable report,
  and reports go only to the developer's intake, for users who chose to share them.) When a report is filed and a Mac of the account that understands feedback is
  connected, the relay shall send it to that Mac at once; otherwise it shall send every report
  that Mac hasn't saved yet right after the Mac's next welcome. A report is sent until a Mac says
  it saved it, then never again. Only Macs get reports (not Linux servers).
- FR-693: (withdrawn 2026-11-23, replaced by spec 014: the relay keeps no readable report,
  and reports go only to the developer's intake, for users who chose to share them.) The Mac app shall save each report it receives as a plain text file of its own in
  the folder `Feedback` inside its data folder, named by its time and id, and tell the relay
  which reports it saved. A report already saved is not written again.
