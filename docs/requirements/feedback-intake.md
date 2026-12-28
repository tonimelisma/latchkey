# Problem reports to the developer: requirements

Spec 014. The how is in [the design](../design/feedback-intake.md), each decision in [the ADRs](../adr/README.md) of plan 014.
Each requirement is one `- **ID**` item ending `[verified]` (a test carries
`Validates: <ID>`) or `unverified: <why>`. Withdrawn requirements are kept, undeclared, at
the end as the record. Some items still carry dated notes of how they came to be; the
requirement is the sentence they qualify.

Status: Built (decided 2026-11-23: "finish all the work without stopping"); amended 2026-11-25
(FR-1440 to FR-1456, everything for the chat).
Replaces spec 001 FR-691 to FR-693 (the relay keeping reports, delivering them to the Mac, the
Mac's Feedback folder), now withdrawn.
Research and the options weighed: `docs/research/2026-11-23-feedback-intake.md`. How: `docs/design/feedback-intake.md`.

## Problem

The AI files a report with the `feedback` tool whenever something done with Latchkey didn't fully
work (spec 001 FR-690). Kept on the Mac, reports took shell calls to read, each needing approval and
cut off at 50 KB; marking them handled was impossible from the AI (Latchkey's shell can't write in
Latchkey's own folder, and macOS refuses a script Latchkey opens in Terminal); reports could hold
codes and account numbers in plain text; and other users' reports never reached the developer.

## Parties

- **A user**: their AI chats, their machines, their account on a relay.
- **A relay operator**: anyone; often the user. Carries every Latchkey call for its accounts.
- **The developer** (the maintainer for Latchkey; a fork's own developer otherwise): owns the intake and
  the development agent. Has no access to any relay, and sees a user's report only when that
  user chose to share.

## User stories

### US1 (P1): I choose whether my problem reports go to the developer
1. Given a new install, then sharing is Off, and the AI sees no `feedback` tool and is never
   asked to file reports.
2. Given I turn sharing on, then the screen says what is sent, that the AI is told to leave my
   secrets out, who can read it, and that I can turn it off at any time.
3. Given I turn it off, then nothing more is sent, and reports not yet delivered are dropped.

### US2 (P1): The AI reports what didn't work, without my secrets
1. Given sharing is on and a tool fails, then the relay files a report by itself (FR-1470).
2. Given the AI files a report, then it describes what failed without my passwords, codes, or
   full numbers: my own AI decides what goes in, as it decides everything else it does.
3. Given my Mac is offline, then filing still works.

### US3 (P1): The developer's agent works through the reports
1. Given reports have arrived, when the developer's agent starts a session, then it sees how
   many are open, reads them, and dispositions each (fixed, duplicate, expected, can't fix),
   without any user's Mac or relay.
2. Given the intake were broken into, then the reports in it can't be read.

### US4 (P2): I run my own relay
1. Given I host a relay, then my users' shared reports go to Latchkey's developer by default
   (they chose to send them); I can point them at another developer's intake, or add a block so
   my relay forwards none.

## Requirements

### Opting in
- **FR-1400** The Mac app shall offer one setting, "Share problem reports with Latchkey's
  developer", Off for a new install. [verified]
- **FR-1401** While sharing is Off, the AI shall not see the `feedback` tool, nor any
  instruction or answer line about it (Constitution III). [verified]
- **FR-1402** When the Owner turns sharing on, the app shall say, before it takes effect, what a
  report holds, that Latchkey sends it by itself without asking the Owner or the AI first (FR-1470), that secrets are left out, that only the developer
  can read it, and that it can be turned off at any time. [verified]
- **FR-1403** The setting shall belong to the account on its relay (the relay answers
  `feedback`); the Mac app sets it. Turning it off shall drop the account's reports not yet
  delivered. [verified]

### Asking the AI to report
- **FR-1405** (amended 2026-12-28 by FR-1470) While sharing is on, the `feedback` tool's description shall say that reporting is
  optional, as what failed is reported by itself, and that the AI can add what the calls don't show: a wrong or
  unclear answer, a workaround, or why it gave up. (The relay's general instructions to the AI are
  fixed for a whole session, so they no longer mention reports at all; FR-1401.) [verified]
- **FR-1406** (changed 2026-12-28 by FR-1470) No tool answer shall ask the AI to file a report. [verified]

### Filing
- **FR-1410** The relay shall answer `feedback` itself (summary, details, and the machines the
  problem involved), whether or not any machine is online. [verified]
- **FR-1410a** The `feedback` tool's description shall ask the AI to name every machine the
  problem involved, whenever one was (decided 2026-11-24: "make claude also name the machines
  involved in the feedback specifically"). [verified]
- **FR-1411** The `feedback` tool's description shall tell the AI that the report goes to
  Latchkey's developer and must not contain passwords, verification codes, full account or card
  numbers, message or email texts, or anything else private that the problem doesn't need. The
  relay doesn't inspect or change what the AI wrote: the user's own AI is trusted with what
  it submits, as with everything else it does (decided 2026-11-23; Constitution X). Withdrawn idea:
  masking on the relay (pattern matching misses and mangles). [verified]
- **FR-1412** A shared report shall hold: the summary and details as the AI wrote them, the AI app, the
  relay's Latchkey version, and for each machine the AI named as involved, or, when it named
  none, for every machine online at the time (decided 2026-11-24), the machine's kind, Latchkey
  version, system version and screen state (locked or not), and a reporter tag that groups one account's reports without identifying it
  (it differs per relay and can't be reversed). It shall hold no account, email address,
  machine name, or relay address. [verified]
- **FR-1412a** A shared report shall hold the id the `feedback` answer gave the AI, so the user's
  chat and the developer's list name the same report (decided 2026-11-24). [verified]
- **FR-1413** The relay shall encrypt each report to the developer's public key from its
  settings before storing or sending it; it never stores a report it could read. [verified]
- **FR-1414** The relay shall send each encrypted report to the intake address from its
  settings, retrying until the intake accepts it, then delete it. A report not accepted within
  7 days shall be deleted, and the relay's log shall say so. [verified]
- **FR-1415** Every relay, self-hosted ones included, shall forward its users' shared reports to
  Latchkey's developer by default: the user decides to send, so the opt-in is the user's (decided
  2026-11-23: "self-hosted relays will relay feedback since it's the end users deciding to send
  it, that's where the opt-in is"). A relay operator may set another intake address and developer
  key (a fork's developer). [verified]
- **FR-1415a** A relay operator may also block forwarding on their relay, as an additional block
  on top of the user's choice (decided: "don't call it an opt out. just say it's an additional
  block"). While blocked, the setting of FR-1400 shall say this relay doesn't forward problem
  reports, and FR-1401 applies. [verified]
- **FR-1416** The answer to `feedback` shall say the report was queued for the developer, and
  never repeat its contents. [verified]

### The intake (the developer's)
- **FR-1420** *Amended 2026-11-25 (FR-1455):* the intake shall accept encrypted reports from anyone, at most 5 MB each (was 64 KB), each
  with a small proof of work, and refuse anything else. [verified]
- **FR-1421** The intake shall limit how many reports one sending address may deliver per hour. [verified]
- **FR-1422** The intake shall never hold the developer's private key; it stores each encrypted
  report with the time it arrived. [verified]
- **FR-1423** With the developer's token, the intake shall list open reports, give one, and
  delete one once the developer's agent has dispositioned it (fixed, duplicate, expected, can't
  fix). [verified]
- **FR-1424** A report shall stay in the intake until it is dispositioned, then be deleted with
  nothing kept: the repository's history (the fixing change and its regression case) is the
  record (decided 2026-11-23: "they stay there until the dev agent dispositions them"; "Just delete
  it. Git is the history"). [verified]
- **FR-1425** The intake shall be a program in this repository that a fork's developer can run
  for themselves. [verified]
- **FR-1426** Latchkey's own intake shall answer at `latchkey-feedback.melisma.net`, which relays
  use by default; it runs on the developer's own server, run outside this repository, with an
  ordinary certificate (the name is public by design: relays must know it, and it only takes in
  encrypted reports; it is not derived from the relay's name, which is never written here,
  CLAUDE.md). The hosted relay keeps its name. [verified]

### The developer's agent
- **FR-1430** The developer's agent shall open reports with the developer's private key inside its
  own session; the key is never in the repository, the intake, or any relay. [verified]
- **FR-1431** Report contents shall never be written to the repository, its pull requests, or CI
  logs; a regression case describes the problem in the agent's own words (CLAUDE.md, "Every
  issue becomes a regression case"). [verified]

### Everything for that chat (decided 2026-11-25)
Why: reports held only the AI's summary and the machines' versions (FR-1412), at most 64 KB. On
2026-11-25 two reports said a shop's checkout "did nothing" in Latchkey's own browser while the
Mac was locked, and nobody could tell why: not the page, its requests, its errors, nor whether it
was drawing. decided: "improve the feedback so in the future it automatically logs everything".
Choices (AskUserQuestion, 2026-11-25): "Everything for that chat"; "Same for everyone, said
plainly"; "Always record, memory only"; "5 MB, screenshots included"; "Hidden world".

- **FR-1440** A shared report shall hold, besides FR-1412, every tool call of the chat that filed
  it, each with its full arguments and the whole answer as the AI got it (images included), its
  time, duration, whether it failed, its call id, and which of the report's machines answered it
  (report format 3). [verified]
- **FR-1441** The chat shall be the connector session the `feedback` call came in on, together
  with each earlier session of the account in the last 24 hours that used one of the same
  Latchkey pages (a page's name is made for one chat; a chat idle for 30 minutes continues on a
  new session). A client without sessions shall get its calls from the same AI app in the
  last 2 hours (those calls also without a session), and the report shall say that other chats
  of that app may be among them. *Fixed 2026-11-27:* this fallback wasn't built, and since
  claude.ai and Claude Code both use the protocol without sessions (2026-07-28), the three
  reports of 2026-11-26/27 came with no calls, no pages, and under a minute of log
  (`TestReportWithoutASessionCarriesTheAppsCalls`). [verified]
- **FR-1441a** When a call carries no connector session but names its chat in
  `_meta["com.anthropic/session"]` (undocumented; seen on most of claude.ai's calls and some of
  Claude Code's), that chat shall be its session for FR-1441, kept only as a hash, and the
  report shall say its chat was the one the AI's app named (ADR 0206). Any client can name its chat in `_meta["latchkey/chat"]`,
  which counts before the connector session: one connection can serve several chats (2026-12-28). [verified]
- **FR-1441b** When the calls name no chat and `feedback` lists the pages its chat used, the
  report shall leave out each call that worked only in other pages, and say which pages narrowed
  it and how many calls were left out (ADR 0206). [verified]
- **FR-1442** A shared report shall hold the relay's own log lines about the account from the
  first of those calls until the report, kept in memory only (the last 500 lines per account, for
  at most 24 hours), never written to disk for this. *Amended 2026-11-29:* each of the account's
  events shall be there once, as the trace's line with the label of the machine it was about
  (reports of 2026-11-29 had every connection event twice, once from the trace and once from the
  log; `TestEachEventIsOnceInTheRelaysLog`). [verified]
- **FR-1442a** The time span a report's logs cover (FR-1442, FR-1444) shall start at the chat's
  first call, and at least 15 minutes before the report. The relay's log lines about itself (its
  start with its version and how long each step took, its shutdown; never an account, a machine, or an address) shall be in
  every account's report for that span, so a call that failed while the relay restarted can be
  told from one Latchkey lost (problem report 2026-11-27: "Bad Gateway" during a restart, which
  the report couldn't show). [verified]
- **FR-1443** For each machine the report involves (FR-1412) that is online and understands it,
  the relay shall ask the machine for its part, and wait for it at most 10 seconds (Constitution
  II). A machine that doesn't answer in time, can't be asked, or is offline shall be listed as
  such, and the report shall be filed without its part. [verified]
- **FR-1444** A machine's part shall hold: Latchkey's log on that machine for the time span
  (only the lines Latchkey's log tool would show, FR-662), its own trace of the chat's calls (the
  answer as it sent it, also when the relay had stopped waiting), and a record of each
  page of the chat's (on a Mac FR-1446 and FR-1447, on a Linux server FR-1446c). The machine shall
  make its part within the relay's 10 seconds however long the chat: the oldest calls' answers
  are left out first, and how long the part took is logged. [verified]
- **FR-1445** The relay shall never offer the request for a machine's part as a tool to the AI,
  and refuse a machine that offers a tool of its name; a machine shall answer it only when the
  relay asks, and record that it did in its log, not as one of the AI's calls. [verified]
- **FR-1446** Latchkey's own browser shall keep, for each open page, a running record in memory
  only, never written to disk, sent only inside a report, and kept with the page's description
  (FR-1447) for 30 minutes after the AI closes the page or leaves it unused, then dropped (at
  once when every page closes together: a pause, a level change, the browser turned off; at most
  10 closed pages, the oldest closed going first; [ADR 0204](../adr/0204-a-closed-page-stays-in-reports-for-30-minutes-and-a-sites-cookie-changes-in-a-row-are-one-line.md)): the last
  300 events (and besides them what went wrong, FR-1446b) of page loads (address, method where known, status, and how each ended: shown, finished, redirected, or failed with its error), requests (FR-1446a), uncaught errors,
  failed promises (the reason's text; for an error, its message), blocked content (security
  policy), changes of the page's visibility, and WebKit ending the page's web process (also
  logged; the page then loads again, as WebKit does by itself, and a dialog it held is
  cancelled). It shall record from a script
  world the page can't see or notice, never by changing the page's own functions (the maintainer:
  "Hidden world"), so recording never changes how a site behaves. [verified]
- **FR-1446a** The record shall hold each request a page of Latchkey's own browser makes as WebKit's
  loader tells it: address (query values left out), method, kind, HTTP status, type, size, time
  taken, and, for one that failed, WebKit's error code; at the report, also the requests that have
  had no answer. It shall never hold a request's or an answer's body, or its headers. A picture or
  font that came fine, and what another site's frame asked for that came fine, is left out. (Problem
  report, 2026-12-21: a shop's checkout stopped working, and none of its recorded requests had a
  status, so a refused request looked like any other.) [verified]
- **FR-1446b** Events of what went wrong (a load or request refused or failed, an error, a failed
  promise, blocked content, the page's web process ending) shall be kept apart from the rest, the last
  200 of them, so a busy page's ordinary requests don't push them out. (The same report: a busy page's older events had made room
  for newer ones.) [verified]
- **FR-1446c** A server's browser shall keep the same record, with the same limits (FR-1446, FR-1446a, FR-1446b), in memory
  only, and a report shall hold it with the page's address (query values left out) and title. Besides page loads,
  requests, and blocked content, it shall hold: each click and key press that arrived, and which element got it; whether a form
  was sent, or why not; the page or an element getting the keyboard and the page losing it; and the requests that were still without an
  answer when Latchkey answered the AI. A key that types a character shall not be named, and no field's value kept. Of a refused
  request's JSON answer it shall hold only the short names and numbers under keys such as `code` and `error`. What the AI typed
  into a password or code field shall be blanked in the report. A page can't tell that it is recorded; so a script's own
  uncaught errors are left out, which Chromium tells only in a way a page can notice. (Problem reports, 2026-12-28: a sign-in failed on a server, and no report could say whether a click
  or key had arrived, a form was sent, or the site had answered.) [verified]
- **FR-1447** At the report, on a Mac, each page of the chat's shall be described as it is, and a page
  of Latchkey's own browser closed in the last 30 minutes (FR-1446) as it was when it closed,
  saying when it closed: its address
  and title, its page source (the DOM, with every field's value and every hidden field's value
  blanked), its record (FR-1446), the names of its site's cookies, also those of the site's other hosts,
  each with its domain (never a value), for a page of Latchkey's own browser the keys of its
  local and session storage with each value's length (never a value; a site's problem
  report of 2026-11-29 showed neither its sign-in host's cookie nor its stored sign-in), whether it is
  drawing (visibility state, focus, animation frames in half a second, its animations counted by state, kept only as counts of WebKit's four states), its window and screen,
  and whether the Mac is locked and its display asleep; and a screenshot of a page in Latchkey's
  own browser. A page in the owner's Safari tabs shall be described only by reading it (address,
  title, page source, visibility, its requests from the page's own timing list, each with when it started, which may be before the AI's work in a tab the owner opened), never by
  showing, moving, or changing anything the owner sees (Constitution IV), and without a
  screenshot. [verified]
- **FR-1448** Passwords and codes shall never be in a report: a code or password the AI passed
  to a tool in that chat shall be blanked wherever it appears in the report (every tool's
  `code` argument counts as one, except the JavaScript of `browser_act` and `browser_script`,
  which is kept and blanked like the report's other text, with what it types blanked: literals
  of a code's shape (4 to 8 digits) and any literal it puts into a field's value; ADR 0207,
  2026-11-29); the trace's own
  blanking (spec 013 FR-1372) holds; cookie values and field values are never collected. What
  the AI types into a password or code field of a page in Latchkey's own browser is known to the
  Mac and blanked (when the check gives no answer, the text counts as a secret); in the AI's
  Safari tabs every text the AI types (4 characters or more) is blanked, since a check of the
  field there would share the action's script and its bookkeeping (security review 2026-11-25);
  saved passwords and codes typed by logins_fill never reach the relay. *Amended 2026-11-29:*
  Google's OAuth access tokens (`ya29.…`) and JWTs shall be blanked by their shape wherever they
  appear, and so shall the answer of a call that runs a command reading a secret store
  (`az keyvault secret show`, `gcloud secrets versions access`, `aws secretsmanager
  get-secret-value`, `security find-generic-password`, `op read`, `vault kv get`, and the like),
  the machine's copy of that answer, and each value it printed wherever else it appears (reports
  of 2026-11-29 held all three in the clear; `TestBlankSecretsFindsTokensAndJWTs`,
  `TestSecretCommandsOutputIsBlanked`). [verified]
- **FR-1449** Each name of the account's machines, the account's email address, and the relay's
  own address shall be replaced in the report by a label ("machine 1"; "the account's email";
  "the relay"), so FR-1412's rule holds for the chat's calls too. [verified]
- **FR-1450** A report shall be at most 5 MB sealed. When it would be larger, the oldest calls'
  answers shall be left out first (each still listed with its tool, time, and that it was left
  out), then the oldest log lines, then page sources cut; the newest screenshot of a page the
  chat used stays as long as anything can. [verified]
- **FR-1451** When an intake refuses a report as too large (an intake from before FR-1420 was
  amended), the relay shall send instead the same report without FR-1440 to FR-1447's parts,
  saying they were left out. [verified]
- **FR-1452** The developer's command shall show a report's summary in its list, and with
  `show <id>` write the whole report to a new folder under the system's temporary folder, never
  inside a repository:
  the report, each call, each image as a picture file, each page's source and record, and the
  logs, as files the developer's agent can read. [verified]
- **FR-1453** The `feedback` tool's description shall say that the report also carries the
  chat's tool calls and answers, Latchkey's logs, and the pages the chat used, so the AI needn't
  copy them into details; details remain what the AI saw, expected, and tried. [verified]
- **FR-1454** Every account shall get the same reports (decided: "Same for everyone, said
  plainly"), and the explanation of FR-1402 shall say in plain words that reports include the
  chat's tool calls with their answers, Latchkey's logs, and the pages the chat used, with
  passwords, codes, and cookie values left out. [verified]
- **FR-1454a** The privacy policy the relay serves shall describe a shared report as it is: what
  went wrong, the machines' versions and screen state, the chat's tool calls with what the AI
  sent and got back, the relay's log lines about the account, each machine's log and its record
  of the calls, and each page's record; that passwords and codes are blanked and names
  replaced by labels; that the relay keeps it at most 7 days (FR-1414) and the intake until the
  developer has dealt with it (FR-1424); and that the relay keeps its last 500 log lines per
  account for at most 24 hours, in memory only (FR-1442) (decided 2026-11-30).
  [verified]

Amended 2026-11-25: FR-1411 (the report's calls hold what the tools answered, which may include
message or email text; FR-1448 and FR-1449 still hold), FR-1412 (FR-1440 to FR-1449 add to it),
FR-1420 (5 MB, FR-1455), FR-1421 (FR-1456).

- **FR-1455** The intake shall accept reports of at most 5 MB sealed. [verified]
- **FR-1456** The intake shall also limit how many bytes one sending address may deliver per hour
  (50 MB) and how many bytes all waiting reports may hold together (5 GB), answering "busy" over
  either. [verified]

### Fast reports that show what happened (2026-11-29)
Why: `feedback` took 24, 29, 35, 52 and 68 s in real use, though a machine's part is waited for
at most 10 s; a click the AI was told had timed out had in fact happened, and the report couldn't
show it; eight image reads that took 10 to 411 ms on the Mac took 3 to 5.8 s at the relay, and
nothing said where that time went.

- **FR-1457** The `feedback` tool shall answer within the machines' part deadline (FR-1443) and 10
  seconds more, whatever is slow (Constitution II); a report not built by then shall be queued once
  it is, and the answer shall say it is being queued. A report over a busy day (a 57 MB trace, 500
  calls, a 3.4 MB part) shall be built in about a second, not the 58 s it took
  (`TestMeasureFeedbackOnABusyDay`, `TestFeedbackAnswersWithinItsDeadline`). [verified]
- **FR-1458** When a machine answers a call after the relay stopped waiting for it (within 10
  minutes of the deadline), the relay shall log it (call id, tool, how late, size) and add the
  answer to the account's trace under the call's id and start, with the outcome `late` and how
  late it came, so a report shows that the action ran (`TestLateAnswerIsLoggedAndPassedOn`,
  `TestReportShowsALateAnswerAndHowAnswersArrived`). [verified]
- **FR-1459** Each call's trace line shall hold the size of the machine's answer as it arrived
  and how long its frame took at the relay from its first bytes to its last; an answer whose
  frame took a second or more shall also be logged, so a slow link shows as one
  (`TestAnswerSaysHowItArrived`). [verified]
- **FR-1460** Each report shall end in one line of the relay's log, for the account, with how
  long each step of building it took (reading the trace, the relay's log, the machines' parts,
  leaving out for size, scrubbing, fitting, sealing, queuing) and what each step handled (lines,
  bytes, calls, what was left out) (`TestMeasureFeedbackOnABusyDay` prints it). [verified]

### Reports without the AI (2026-12-28)

Why: an agent failed to sign in to a shop and gave up; whether a report came, and what it said, was up to the AI, and the same
chat sent one for each error. The maintainer: "couldn't the feedback tool be deterministic, and automatically submit all the data".

- **FR-1470** While sharing is on, the relay shall file a report by itself for each chat in which a call of a machine's tool was
  answered with an error, wasn't answered in time, or was a click after which nothing on the page changed (the machine says so in its result). A machine that is
  offline doesn't count, nor does a call that a person stopped. It shall file it once the chat has made no call for 10 minutes, or 2 hours after what went wrong
  first, at most one for a chat in 2 hours, for at most 50 chats of an account at a time, with all that FR-1440 to FR-1449 name, a summary and details of the relay's own (each call's time, tool,
  and what went wrong), and marked as automatic. It counts toward the account's reports in an hour. What waits shall survive a restart of the relay, and
  be dropped when sharing is turned off. [verified]
- **FR-1471** A report the AI or its app files shall stand for the one the relay would have filed for that chat until then. [verified]
- **FR-1472** A report shall hold an id of its chat, a hash, so that two reports of one chat are seen to be; none for an app
  that names no chat and has no session. [verified]
- **FR-1473** The answer to a call that went wrong (FR-1470) shall carry `_meta["latchkey/report"]: "wanted"` while sharing is on. A client can then send its own side of the
  chat (what the person asked, what the AI answered and did, the model) in `_meta["latchkey/transcript"]` of a `feedback` call: JSON of at most 300,000 bytes in
  a form of its own. The report shall hold it, blanked and labelled like the rest, or say that it was too long. [verified]

## Success criteria

- **SC-1401** With sharing Off, no `feedback` tool and no line about it appears (test suite). [verified]
- **SC-1402** A report filed with sharing on reaches the intake encrypted; the relay's database
  and the intake's hold no readable report at any time (test suite). [verified]
- **SC-1403** The `feedback` tool's description names what must stay out of a report (test). [verified]
- **SC-1405** A report filed through a real MCP client after browser and shell calls holds each
  call's arguments and answer, the relay's log, and each machine's part; a code passed to a
  tool is nowhere in it; a machine that doesn't answer in 10 s is listed as such (test suite). [verified]
- **SC-1406** A page in Latchkey's own browser leaves no record on disk, and its record is gone
  once it closes (test suite). [verified]
- **SC-1404** The developer's agent lists, opens, and dispositions reports with no user's machine
  or relay involved. [verified]
