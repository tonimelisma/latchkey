# Several machines and Linux servers: requirements

Spec 010. The how is in [the design](../design/multi-host.md), each decision in [the ADRs](../adr/README.md) of plan 010.
Each requirement is one `- **ID**` item ending `[verified]` (a test carries
`Validates: <ID>`) or `unverified: <why>`. Withdrawn requirements are kept, undeclared, at
the end as the record. Some items still carry dated notes of how they came to be; the
requirement is the sentence they qualify.

Status: Built (2026-11-01; the maintainer asked on 2026-10-31 for the plan and the build in one go,
without a review stop). Plan: [the design](../design/multi-host.md).
Scope: one Owner pairs several machines with one account (Macs, and Linux servers without a
screen), and the AI reaches all of them through the one connector. On a Linux server the AI gets
Shell and Files, the same tools as on the Mac.
Out of scope for now (decided 2026-10-31): status tools for a machine (the Mac has none either;
spec 001 FR-063 withdrawn), and server tools for services, containers, packages, processes, and
the network. Linux desktops (screen, apps). Windows. A Linux server's browser is
[spec 017](linux-browser.md).

## Problem

Latchkey reaches one Mac. Many Owners also have a home server, a Raspberry Pi, or a rented
server, which sit behind a router or firewall just like the Mac. Today the AI can't reach them,
and pairing a second Mac replaces the first (spec 001 FR-053).

## Who

- **The Owner**: as in spec 001. Has one or more Macs and may have Linux servers. On a server
  they work in a terminal over SSH.

## User stories

### US1 (P1): All my machines behind one connector
1. Given my Mac and my home server are paired, when I ask the AI "how full is the disk on
   homeserver?", then the AI runs a command there and answers.
2. Given only one of my machines is online, when I ask for something without naming a machine,
   then the AI uses that one.
3. Given two machines could do it, when I don't say which, then the AI asks me or picks by
   name, never guesses silently.
4. Given homeserver is off, when I ask about it, then I hear at once that it's offline and since
   when, and my Mac keeps working.
5. Given a job across machines, when I ask "copy the backup log from homeserver to my Mac's
   Desktop", then the AI does it in one conversation.

### US2 (P1): Pair a server without a screen
1. Given I'm logged in to my server over SSH, when I run Latchkey's setup, then it shows a link
   and a short code, I approve it in a browser on my phone or Mac, and the server is paired.
2. Given the server restarts, then Latchkey comes back on its own, with nobody logged in.

### US3 (P1): Shell and Files on a server
1. Given Shell is On on the server, when I ask the AI to check why a backup failed, then it can
   read logs and run commands, with sudo where I allowed it without a password.
2. Given a photo or a PDF on the server, when I ask about it, then the AI can look at it.
3. Given I turn Shell off on the server, then the AI no longer sees Shell for that server.

## Requirements

### Several machines on one account

- **FR-1001** The Owner shall be able to pair several machines with one account, Macs and Linux
  servers in any mix. Pairing another machine shall add it, never replace one (withdraws spec
  001 FR-053, decided 2026-10-31). [verified]
- **FR-1002** Each machine shall have a name, by default its own (a Mac's computer name, a
  server's hostname), which the Owner can change on that machine (decided 2026-10-31). Two
  machines on one account shall never share a name. Letter case, and a curved or a straight apostrophe, make no
  other name, also when the AI names a machine. [verified]
- **FR-1003** One connector address shall reach every machine on the account (decided
  2026-10-31). [verified]
- **FR-1004** A tool shall appear to the AI while at least one paired machine offers it. A tool
  that works on more than one kind of machine (Shell, Files) shall appear once, not once per
  machine, and the AI shall say which machine a call is for. [verified]
- **FR-1005** When the AI calls a tool without naming a machine and exactly one online machine
  offers it, that machine shall run it. Otherwise the relay shall answer at once with the
  machines that offer the tool, each with whether it is online (decided 2026-10-31). [verified]
- **FR-1006** The AI shall be able to list the Owner's machines: name, kind (Mac or Linux),
  the Latchkey and operating system versions it last reported (decided 2026-11-04), online or
  last seen, and the tools each offers. The answer shall say that a tool the chat doesn't have
  was turned on after the chat read its tools, and that a new chat has it. [verified]
- **FR-1007** When the AI names a machine that has the tool turned off, or that doesn't offer it,
  the answer shall be as if the tool didn't exist on that machine; the machine shall not be named
  among those offering it (Constitution III, per machine). [verified]
- **FR-1008** When a named machine is offline, the answer shall come at once, name the machine,
  and say since when and why if known (as spec 001's offline answers). The other machines shall
  be unaffected. [verified]
- **FR-1009** The state line added to every answer (spec 001 FR-065) shall name the machine that
  answered. [verified]
- **FR-1010** Every audit record and activity entry shall name the machine (spec 001 FR-630 to
  FR-637). [verified]
- **FR-1011** The Owner shall be able to see their paired machines and remove one, on the machine
  itself and on the relay's account page, for a lost, stolen, or wiped machine (decided
  2026-10-31); removing only takes access away. [verified]
- **FR-1012** Pairing a Mac while other machines are paired shall say it adds this Mac (spec 001
  FR-054's warning that it replaces the current pairing changes accordingly). [verified]

### Linux server: running and pairing

- **FR-1020** Latchkey shall run on 64-bit Linux with systemd, Intel and Arm, with no screen or
  desktop; it shall be tested on Ubuntu and Debian (decided 2026-10-31). unverified: live-only: needs the tests run on an Arm (arm64) Linux server; the checks run them on Debian (e2e linux); the arm64 program is built for each release but never run by a test
- **FR-1021** Latchkey shall run as the Owner's own account on the server, start when the server
  starts, and keep running with nobody logged in (decided 2026-10-31). [verified]
- **FR-1022** When the Owner runs setup on the server, it shall show a link and a short code; the
  Owner approves it in a browser on any device, signed in to the relay, on a page that names the
  server; the code shall expire after a short time and work once (decided 2026-10-31). The code
  shall be typed on that page, never carried in a link, and the page shall say when the machine
  asked and that the machine chose its name, so a code someone else sent can't be approved with
  one click (security review, 2026-10-31). [verified]
- **FR-1023** The server shall only connect out to the relay, never accept connections
  (Constitution I). [verified]
- **FR-1024** The Owner shall turn Shell and Files on and off on the server itself, with a command
  and its settings file; the relay shall never be able to turn anything on (decided 2026-10-31).
  Shell has Off and On; Files has Off, Read only, and Read & write. A newly paired server starts
  with Shell On, Files Read & write and no browser (spec 017 FR-1709), as the Mac (spec 003 FR-209, spec 004 FR-308), with no
  question at setup (decided 2026-10-31). [verified]
- **FR-1025** The Owner shall be able to pause all of the AI's access on the server with a command,
  as the Mac's Pause (spec 001 FR-602 to FR-604). [verified]
- **FR-1026** Latchkey shall be installed on a server with one command that downloads a signed
  release. It shall check for a new release every 5 minutes, check its signature, update itself, and go
  back to the previous version when the new one doesn't connect to the relay (decided 2026-10-31; every
  5 minutes 2026-12-28). [verified]
- **FR-1061** While something goes on that the new version can't take over (a script in a page, a page's question, a file on its
  way from a page; every command too when the new version takes nothing over), Latchkey shall not go over to it by itself, for
  at most 24 hours after it found the release (2026-12-28, 2026-12-30). [verified]
- **FR-1083** When Latchkey goes over to a new version on a server, running commands, what commands left running and their tasks
  shall go on, and the new version shall show their output, take input for them, stop them and tell how they ended. When the
  new version can't be started, the service shall restart as before (2026-12-30). [verified]
- **FR-1084** When Latchkey goes over to a new version on a server, the pages open in its browser shall stay open under their
  names and with their references, without being loaded again, and what was typed for the AI shall stay hidden (2026-12-30). [verified]
- **FR-1027** The Owner shall be able to uninstall Latchkey from a server with one command that
  removes its service, program, settings, and data, and unpairs the server (Constitution IV). [verified]
- **FR-1028** After installing, the `latchkey` command shall be on the Owner's path in a new login
  shell (found missing by the end-to-end check, 2026-11-01). [verified]
- **FR-1029** A release's signature shall cover its version and processor type as well as its
  contents, so an older release can't be offered as a newer one (security review, 2026-10-31). [verified]
- **FR-1060** After a Linux release is published, the release script shall download it and check that each
  binary matches `SHA256SUMS` and has a signature that an installed server accepts. [verified]

### Linux server: Shell

- **FR-1030** While Shell is On, the AI shall run commands on the server as in spec 004 FR-301 to
  FR-305 and FR-309 to FR-312: in the Owner's login shell, in a chosen folder, in a terminal, with
  jobs that keep running, input, stop, and a limit of 32 at once. [verified]
- **FR-1031** Commands may use sudo (decided 2026-10-31; spec 004 FR-306 stays for the Mac). When
  sudo would ask for a password, the command shall not wait: the AI gets at once an answer saying
  sudo needs a password on this server and that the Owner can allow it without one (decided
  2026-10-31). [verified]
- **FR-1032** Leftovers shall be handled as on the Mac (spec 004 FR-313 to FR-316, FR-321,
  FR-324, FR-326, FR-327): each command has its own scratch folder, and when it finishes,
  what it left running is stopped and the scratch folder removed, unless the AI asked to keep
  them for a time. This includes what a command started with sudo. While any command is running or
  its leftovers are kept, Shell's answers, and no other tool's, shall end with a line naming those
  commands and when each lease ends. There is no write fence on a
  server (decided 2026-10-31: a fence blocks sudo); spec 004 FR-317 to FR-320, FR-325, FR-328 to
  FR-330 are for the Mac only. [verified]
- **FR-1033** A removed scratch folder shall be deleted, not kept in a trash (as FR-1042). [verified]
- **FR-1034** When Shell is turned off or access paused, no command shall start afterwards, even
  one whose call arrived just before (security review, 2026-10-31). [verified]
- **FR-1037** When a command that ran for 5 minutes or longer ends by itself on a server, the Owner's Macs that are online
  shall show the notification of spec 004 FR-340, with the server's name. The relay shall pass on the command's first line (at
  most 200 characters), its time and its exit status, and neither store nor log them, and
  not more than 10 at once and one a minute from a server; a Mac that is away isn't told later
  (maintainer 2026-12-27: "both 2"). [verified]

### Linux server: Files

- **FR-1040** While Files is Read only or Read & write, the AI shall search files by name and
  content, list a folder, see a file's details, and read a file: text, the text of PDFs and
  documents, and images as images (as spec 003 FR-211). [verified]
- **FR-1040a** Reading an RTF file or a web page (HTML) shall give its text: without formatting codes,
  tags, scripts, styles or comments, and without loading anything it names (maintainer 2026-12-27). [verified]
- **FR-1040b** A PDF without text that can be read, such as a scan, shall be shown as a picture of one page,
  with its number and how many there are; `offset` picks the page, from 0, as on the Mac (spec 003 FR-211;
  maintainer 2026-12-27). [verified]
- **FR-1040c** A search shall look inside PDFs and documents (.docx, .odt, RTF) of up to 20 MB too, after every
  name and plain text, the newest first while its 20 seconds last, and say how many it didn't get to
  (maintainer 2026-12-27). [verified]
- **FR-1041** While Files is Read & write, the AI shall create and change text files, edit a
  passage, create folders, and move, rename, copy, and delete files and folders (as spec 003
  FR-202, FR-204). [verified]
- **FR-1042** Deleting on a server shall delete for good (decided 2026-10-31; spec 003 FR-213 stays
  for the Mac). The tool's description and answer shall say so. [verified]
- **FR-1043** Files shall reach every file the Owner's account can open; Files itself never uses
  sudo. Latchkey's own files can be read but never changed, moved, or deleted (as spec 003 FR-215,
  FR-210). [verified]
- **FR-1044** File contents shall be marked as content, not instructions, and results shall stay
  within the AI's result size (as spec 003 FR-216, FR-217). [verified]

### Linux server: activity

- **FR-1050** Every command and file change on a server shall be recorded in an activity log on
  the server, readable by the Owner with a command, and in the relay's audit trail; the server itself shows no
  notifications (decided 2026-10-31; the Macs tell of long commands, FR-1037). The server's log shall be compared with the relay's as the
  Mac's is (spec 001 FR-630 to FR-637). Since 2026-11-15 the log is in daily files with
  arguments and results in full (FR-1057). Since 2026-12-08 a server also checks the relay's
  chain from its last checkpoint and sends checkpoints as the Mac does (spec 001 FR-634b to
  FR-634d), without a chain of its own. [verified]
- **FR-1050a** When the program stops on a server while calls are running (it is killed, or the
  server restarts), it shall record each at its next start, before its first comparison with the
  relay's audit, as ended by that stop, with its tool and arguments; never a call the log already
  has (the Mac's FR-667). Its connection shall not wait for this. [verified]
- **FR-1051** The activity log shall be readable only by the Owner's account. [verified]

### Linux server: full traces in daily files (decided 2026-11-15; spec 001 FR-680 to FR-686)

- **FR-1057** The server's activity log shall be kept in files of one day each (UTC), only ever
  appended to, with every call's arguments and result in full (images included; until 2026-11-15
  they were cut to 4,000 and 2,000 characters), readable only by the Owner's account and not
  encrypted (decided 2026-11-15: a key on the same account would protect nothing from commands
  the AI runs there). Formats: spec 001 `contracts/trace-files.md`. [verified]
- **FR-1058** The single log file of earlier versions shall be left as it is, never written again,
  and still read by `latchkey activity`, the comparison with the relay, and `latchkey_log`. [verified]
- **FR-1059** `latchkey activity export`, optionally from and to a day, shall write the server's
  whole trace in the export line every side writes (spec 001 FR-686). [verified]

### Linux server: Latchkey's log for the AI (decided 2026-11-03: "fix everything, properly")

Why: the Mac offers the AI its own recent log lines so the AI can find out why Latchkey isn't
working (spec 001 FR-662 to FR-665); a server the AI can't diagnose is the same problem.

- **FR-1052** A server shall offer the AI the same read-only tool as the Mac's (spec 001 FR-662),
  with the same name and arguments, whatever Shell's and Files' levels, while it is connected;
  while access is paused it shall refuse it like every call. [verified]
- **FR-1053** The tool shall return only the program's own events recorded as public: never
  the AI's calls, their arguments or results, commands, call IDs, file paths, the relay's address
  or network addresses, and never an event recorded before the server could tell which of its
  events were public. When an event's words for the Owner hold such a detail, the server shall
  record a public version without it, or none. [verified]
- **FR-1054** When the AI asks, the tool shall answer as the Mac's does (spec 001 FR-664): the
  newest lines, newest last, 200 unless the AI asks for another number up to 1000, optionally of
  one kind of event only; each line with the time in the server's time zone, the kind, whether it
  was an error, and the text; the version that answered; and the oldest lines left out, saying
  how many, when they wouldn't fit in one answer. [verified]
- **FR-1055** When the activity log can't be read, the tool shall return this run's lines from
  memory instead and say so (as spec 001 FR-665). When it can't be read through within 5 seconds, the
  tool shall return the lines it found and this run's from memory, and say that earlier ones may be missing. [verified]
- **FR-1056** The server shall record, as such events, its start and stop, each connection and
  why it ended, why it isn't connecting, an answer it couldn't send, setting and pause changes,
  updates and failed update checks, and the audit check, each in words without the details of
  FR-1053 (so a server that won't connect says why); the same failure repeated while
  reconnecting shall be recorded once. [verified]

### Long work as a task (maintainer 2026-12-28: "could we have background tasks, too, that wake the agent when they're done?")

- **FR-1070** When a command or a page's script goes on after its call must be answered, and both the AI's app and the machine know
  tasks, the relay shall answer with a task of the MCP extension `io.modelcontextprotocol/tasks`; otherwise with the
  plain answer. [verified]
- **FR-1071** When the app asks about a task, the relay shall say whether it still runs and, once it ended, give its result as the
  tool gives it, also when that is a failure. While its machine can't be reached, the task shall count as running, with
  why nothing is known. [verified]
- **FR-1072** When the app stops a task, the machine shall stop the command or script. Only apps of the Owner's account shall be
  told anything of a task, and the tools the relay uses for this shall never be shown to the AI. [verified]
- **FR-1073** A server shall keep a task's result for a day after its end, also across a restart of Latchkey. [verified]
- **FR-1074** When Latchkey stops while a task runs, the task shall end with a result that says so. [verified]
- **FR-1075** While the Owner has paused the AI's access, no task shall give its result; the app is told that access is
  paused. [verified]
- **FR-1076** When a command, or a script in a page of the AI's, goes on after its call on a Mac and the AI's app takes tasks, the Mac
  shall make a task of it (maintainer 2026-12-29: "Build it for the Mac"). [verified]
- **FR-1077** The result of a command's task shall have all output that is kept, also what an answer on the way showed. [verified]
- **FR-1078** When the app stops a task on a Mac, the Mac shall stop the command, or the script in Latchkey's own browser by loading its
  page's address again; in Safari it shall give up the script's result. [verified]
- **FR-1079** A Mac shall keep a task and its result for a day after its end, also across a restart of Latchkey, and on disk only
  encrypted with the activity log's key. [verified]
- **FR-1080** When Latchkey quits or stops on a Mac while a task runs, the task shall end with a result that says so. [verified]
- **FR-1081** When the Owner pauses the AI's access or turns off the tool that began a task on a Mac, the task shall end with that
  reason. [verified]
- **FR-1082** While a task runs whose work knows how far it is, the machine shall say so, in words a person can read too, each time the app asks about the task; when a
  stop of Latchkey ends it, the result shall say what is left of its work, and where. [verified]

## Success criteria

- **SC-1001** From the phone, with a Mac and a server paired, "how full is homeserver's disk?" is
  answered from the server, and "what's in my Mac's Downloads?" from the Mac, in one
  conversation. [verified]
- **SC-1002** With the server off, a call for it answers "offline" within a second, and a call
  for the Mac still works (test suite). [verified]
- **SC-1003** A server paired over SSH with no browser on it; after a reboot it is online again
  with nobody logged in. [verified]
- **SC-1004** With Shell off on the server, the AI's machine list doesn't show Shell for it, and a
  call naming it is answered as if the tool didn't exist there (test suite). [verified]
- **SC-1005** A command that starts a background process with sudo leaves nothing running once
  it finishes (test suite). [verified]
- **SC-1006** The AI looks at a photo stored on the server. [verified]

## Edge cases

- Two machines with the same hostname: the second gets a distinct name at pairing.
- A machine renamed or removed while the AI still uses the old name: the answer says the name is
  unknown and lists the machines.
- AI apps keep their own copy of the tool list. Linux adds no tool Mac Owners don't already
  see, so pairing a server changes no tool names; the machine list comes from a tool call, never
  from the tool list.
- A Mac and a server offering Files at different levels: the change tools appear (the Mac offers
  them); a call naming the read-only server is answered as if they didn't exist there.
- sudo configured to ask for a password for some commands only: those commands get the FR-1031
  answer; others run.
- A server without systemd, or 32-bit: setup says it isn't supported and stops.
- The server's disk full or clock wrong: setup and the connection say so plainly.
