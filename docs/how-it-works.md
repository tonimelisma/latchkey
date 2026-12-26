# How Latchkey works

The details behind [the README](../README.md): what runs where, what Claude can use, how you stay in control, and how each part is set up.

Latchkey lets Claude on the web, Claude Desktop, and the Claude phone apps use your Mac, even
when it sits at home behind a router with the lid closed. From your phone, ask Claude to add eggs
to your grocery note, find what Sarah said about Saturday, send a text, read a PDF in Downloads,
run a command, check a site you're signed in to in Safari, or look at your screen. When the Mac is
asleep or offline, Claude says so right away, and why, instead of hanging.

Linux servers can join too: a home server, a Raspberry Pi, or a rented server, all behind the
same connector. Claude lists your machines, picks the one you mean, and runs commands or reads
and changes files there.

Free and open source (Apache-2.0). Apple silicon Macs, macOS 26 or later; 64-bit Linux with
systemd (Intel or Arm).

## The parts

```
Claude (web, Desktop, phone)  ──HTTPS──▶  Latchkey relay  ◀──outbound WebSocket──  Mac app (menu bar)
                                          (always on)     ◀──outbound WebSocket──  Linux server program
```

- The **Mac app** lives in the menu bar and keeps one outbound connection to the relay. Nothing
  connects in to your Mac: no open ports, no router settings, no tunnels.
- The **Linux server program** is one file, run by systemd as your own account. It too only
  connects out.
- **Several machines, one connector.** Pair as many Macs and servers as you like with one
  account. A tool both kinds offer appears once, with a `machine` argument; Claude's `machines`
  tool lists your machines, whether each is online, and what each offers, and every answer
  names the machine that answered and your other machines.
- The **relay** is the MCP server Claude connects to as a custom connector. It handles sign-in
  (passkeys, no passwords), remembers your Mac's last state, and answers instantly when the Mac
  is away. Claude asks for your approval every time it connects: Latchkey's Allow page appears on
  each sign-in from a Claude app, and nothing is approved silently.
- **Claude's work leaves nothing behind.** A shell command writes only to its own scratch folder, the folder it
  runs in, Downloads, package caches, and what Claude declares; opening apps, scripting other apps, and
  changing settings work only when Claude declares them; what it leaves running is stopped when it
  finishes unless Claude asks to keep it for a while, however it slipped away; its scratch folder goes to the Trash. Each of
  Claude's web pages (in Latchkey's own hidden browser) closes after 30 minutes unused. The Activity window's Left Behind view lists what was kept, removed,
  and made, and you're notified only of what nobody meant to leave.
- **You see who has access.** Latchkey's Settings window and your account page list the Claude apps that can use
  your Mac, and you can remove any one of them.
- **You choose what Claude can do.** Each capability has a level in Latchkey's Settings window; a capability that's
  off doesn't exist as far as Claude knows. Most have Off, Read only, and Read & write; Shell, WhatsApp,
  and Location & Maps are Off or On. Claude sees 25 tools from a Mac, plus the relay's `machines`. Latchkey never disturbs the person at the Mac: nothing comes to the front and no app they may be using is driven, except computer control (Constitution IV):

  | Capability | Read only | Read & write adds |
  |---|---|---|
  | Notes | `notes_find`, `notes_read` | `notes_change` (create, append, replace, edit, rename, move between folders, create folders, delete notes or folders to Recently Deleted; notes with checklists, links, or images are read but not changed) |
  | Messages | `messages_find`, `messages_read` (with tapbacks, replies, edits) | `messages_send` (text and files, to a person or an existing conversation; through Messages' scripting, no window) |
  | WhatsApp (WhatsApp for Mac's database; current while that app runs) | `whatsapp_find`, `whatsapp_read` | (nothing: sending was withdrawn on 2026-11-07) |
  | Files | `files_find`, `files_read` (text, PDFs, documents, images) | `files_change` (write, edit, folders, move, copy, Trash) |
  | Shell | | `shell_run`, `shell_check` (long and interactive commands; writes fenced, leftovers removed) |
  | Browser (Claude's pages in Latchkey's own browser with your Safari logins; your Safari tabs when you ask) | `browser_look` | `browser_act` (click, type, script, answer a page's dialog, close a page), `human_captcha` (hands a CAPTCHA in Claude's page to a human, who solves it and gives control back; only with a model and API key set) |
  | Computer control (while unlocked) | `computer_look` | `computer_act` (mouse, keyboard, apps) |
  | Calendar (every account on the Mac) | `calendar_find` (events, free time) | `calendar_change` (create, move, repeat, delete) |
  | Reminders | `reminders_find` (with flags, tags, subtasks, sections) | `reminders_change` (create, complete, change, delete; new and deleted lists; flags, tags, subtasks, and sections aren't changed) |
  | Contacts | `contacts_find` (cards, photos) | `contacts_change` (create, change, delete; groups and their members) |
  | Location & Maps | `location_read`, `maps_find` (places, directions, travel times) | |

- **You see what Claude did:** a notification for every change and every new Claude connection,
  a busy dot while it works, and recent activity in the menu (what was run, read, or opened).
- **You see at a glance whether Claude can reach your Mac:** a solid key in the menu bar when it
  can, a key with a line through it when it can't, and a small mark when paused or when setup
  isn't finished.
- **It stays connected by itself:** after a dropped network, a sleep, or a relay restart, the app
  reconnects on its own and never gives up while it's paired; only one copy of it runs at a time.
- **You hear when a permission goes missing:** if one of Latchkey's macOS permissions or settings
  is turned off later, a notification says which one; click it to turn it back on.
- **You can pause Claude in one click:** Pause Claude's Access in the menu stops everything that
  is running and answers every request with "paused" until you resume, even across restarts.
- **Every answer carries the Mac's state** (battery, or "no battery" on a Mac without one, power,
  keep-awake), so Claude can warn you before the Mac sleeps.
- **Keep-awake:** while connected, the app keeps the Mac awake, lid closed included, and lets it
  sleep when the battery reaches 15% or it gets too hot.
- **What is kept:** a full trace of every call (what Claude asked, everything it got back,
  screenshots included, how long it took, which Claude app, and Claude's own words for who it was
  and why, like "Claude Duet: plan a trip") is kept on the Mac, on each Linux
  server, and on the relay, in files of one day each that are only ever added to: no age limit,
  and no update or migration rewrites them. On the Mac it is encrypted with a key in your
  Keychain and checked for changes, until you uninstall the app; on a Linux server it is a plain
  file only your account can read; on the relay it is encrypted with the relay's own key, and
  deleted with your account. The relay stops writing traces while its disk has less than 2 GB
  free, and never deletes old ones to make room. Every side exports the same line format (the
  Activity window's Export…, `latchkey activity export` on a server, Download full activity on
  the relay's account page), so traces join up by call. The relay's database also keeps a list
  of which tools ran, plus connections, sign-ins, and refused requests, until you delete your
  account; after each connection the Mac checks its log against that list, call by call. Text written
  by others (messages, web pages, files) is marked as content, not instructions. Besides the
  relay, the app reaches one other place: once a day it asks GitHub for the list of Latchkey
  releases, with no account or cookies, to tell you in its menu when a newer version is out.

## What it looks like

| Setup: connect, then answer macOS's questions | |
|---|---|
| <img src="images/setup-connect.png" width="400" alt="The setup window's first step: enter your relay's address and click Connect. Three more steps follow: macOS's questions, System Settings, and Safari's setting."> | <img src="images/setup-questions.png" width="400" alt="The second setup step: a checklist of macOS's questions (Notifications, Contacts, Calendars, Reminders, Location, Local network, Notes, Messages, Safari) with an Ask Now button."> |
| **Settings → What Claude Can Do:** a level for each capability | **Settings → Permissions:** every macOS approval and whether it's given |
| <img src="images/settings-capabilities.png" width="400" alt="The What Claude Can Do tab: Notes, Messages, Files, Browser, Computer Control, Calendar, Reminders, and Contacts at Read & Write; Shell and Location & Maps On."> | <img src="images/settings-permissions.png" width="400" alt="The Permissions tab: Keep This Mac Awake, Full Disk Access, Notifications, control of Notes, Messages, and Safari, Contacts, Calendars, Reminders, Location, Local Network, Safari JavaScript, Screen Recording, Direct Screen Access, and Accessibility, each Allowed."> |

The pictures are drawn by the Mac app's own views with sample data (`macos/scripts/readme-shots.sh`
redraws them).

## Setting up the Mac app in detail

1. **Install the Mac app.** Open `Latchkey.dmg`, drag Latchkey to Applications, and open it
   (there's no release yet). The setup window has five steps, one open at a time.
2. **A relay.** No relay yet? The first step's **Copy Request** gives you a request to paste into
   the Code tab of the Claude app (Claude Code, part of Claude's paid plans). Claude Code then
   sets up a relay for you on Google Cloud's free tier, about 20 minutes, and walks you through
   every step below ([its guide](setup-with-claude.md)). To run one yourself, see
   [self-hosting.md](self-hosting.md).
3. **Connect** (setup step 1). Paste your relay's address and click Connect. Your browser opens:
   sign in with your passkey, or create your account on a new relay, and click Allow.
4. **macOS's permissions** (setup steps 2 to 4). Latchkey asks every macOS question any
   capability can use, whatever you turn on, so macOS never stops to ask while you're away:
   Notifications, Contacts, Calendars, Reminders, Location, Local Network, and control of Notes,
   Messages, and Safari. Then it opens each System Settings page you need, one after
   another: keep-awake, Full Disk Access, Screen Recording, and Accessibility. Last, Safari's
   "Allow JavaScript from Apple Events". You choose later what Claude may actually do, in
   Latchkey's Settings window; the Permissions tab there shows each approval.
5. **Add Latchkey to Claude** (setup step 5). Click **Add to Claude**: Claude opens in your
   browser (sign in to Claude if it asks) with its "Add custom connector" form filled in, noting
   that the details came from a link. Click Add; Claude shows the settings it found, so change
   nothing, click Add once more, then Connect. On the Latchkey page that opens, sign in with your
   passkey and click Allow. The step gets a checkmark once Claude is connected; until then the
   menu bar icon keeps its mark and setup opens at start. Your relay's account page has the same
   button. By hand: on claude.ai, click Customize, then Connectors, then Add custom connector,
   and paste your relay's address with `/mcp` right after it, for example
   `https://relay.example.com/mcp`. The connector belongs to your Claude account, so Claude on
   the web, in Claude Desktop, and in the phone apps all have it.
6. **Ask Claude:** "What's in my grocery note?", "What did Sarah say about dinner?", "How much
   disk space is free?".

**Uninstall:** move Latchkey to the Trash. It disconnects from your account, restores normal
sleep, removes its background items and local data, and quits.

## Add a Linux server

On the server, as yourself (not root), with your relay's address (your relay's account page,
under Add a machine, shows this line with the address filled in, ready to copy):

```sh
curl -fsSL https://raw.githubusercontent.com/tonimelisma/latchkey/main/linux/install.sh | sh -s -- https://relay.example.com
```

It shows a code: open your relay's `/link` page on any device where you're signed in, type the
code, and click Connect. The service starts (sudo asks for your password once if it needs one),
comes back after every reboot, and updates itself, checking each update's signature. On the
server, `latchkey shell on|off` and `latchkey files off|read|write` choose what Claude can do
there (Shell on and Files read & write to start), `latchkey pause` stops everything, `latchkey
activity` shows what Claude did (`latchkey activity export` writes the full trace), and
`latchkey uninstall` removes it all. Commands run in bash
as you; sudo works for what you allowed without a password and otherwise answers at once (it
never waits for one); whatever a command leaves running is stopped when it finishes, sudo's too.
Deleting a file on a server deletes it for good. As on a Mac, Claude can always read
Latchkey's own recent log on the server (connections, settings, pause, updates), never what it
did there, file names, or the relay's address. Details:
[docs/design/contracts/server-program.md](../docs/design/contracts/server-program.md).

## Add a browser that works while your Mac is off

A container with a Chromium of Claude's own, for any computer that runs Docker, the relay's too.
Save [seccomp.json](../linux/browser/seccomp.json) beside where you run this (it lets Chromium's own
sandbox work inside Docker), and put in your relay's address:

```sh
docker run -d --name latchkey-browser --restart unless-stopped \
  --security-opt seccomp=seccomp.json --security-opt no-new-privileges --cap-drop ALL \
  -v latchkey-browser:/home/latchkey -e LATCHKEY_RELAY=https://relay.example.com \
  ghcr.io/tonimelisma/latchkey-browser:latest
```

`docker logs latchkey-browser` shows a code; type it on your relay's `/link` page as for a server;
the page says that this machine gets your passwords (below).
The container appears as a machine called Browser (`-e LATCHKEY_NAME=…` for another name).

Claude can open and read pages there, click, type, choose from lists, answer a page's questions
and look at a picture of the page. It has no Shell and no Files, saves and sends no files, and runs no
scripts in pages. Some sites (Reddit and Etsy on 2026-12-25) refuse a browser like this one. It can
open whatever that computer's network reaches, a router's page too.

It can sign in with your passwords while your Mac is off. If Latchkey on your Mac holds your sign-ins
(its menu: Export Passwords to Latchkey…), it sends all of them to this browser as soon as both are
online, and again after each export; you do nothing for a new container. Removing them on the Mac
removes them here; turning Sign-in off there, or uninstalling the app, does not. Claude sees sites and
user names, never a password. The sessions it opens are its own, not your Mac's or Safari's.

The passwords pass through your relay, which keeps none of them, and are stored unencrypted on the
container's volume, with the browser's open sessions. **Whoever can read that volume, or runs the relay,
can get them**, so add this browser only on a computer and a relay you trust as much as your Mac.
Removing the machine on your relay's page deletes the passwords from the container when it is next
online.

Pairing the container again, with another account or relay, deletes its passwords and signs it out everywhere.

To update, pull the image and make the container again: a new one comes out at least every week. It
stays connected and signed in.

If you removed the machine on your relay's page, restart the container to get a new code.

## Run your own relay

One container with one data volume, behind HTTPS. See
[docs/self-hosting.md](self-hosting.md).

Out of the box, a relay accepts only Claude's own apps; other apps must be allowed by the person
running it (`ALLOWED_CLIENT_HOSTS`). The relay's signing keys are encrypted on disk under a key
file kept apart from the database. If others sign up on your relay, set `OPERATOR_NAME` and
`OPERATOR_CONTACT`: the relay then publishes its own terms and privacy policy. To deal with
abuse, the relay has commands to list, suspend, and delete accounts and to block addresses; a
suspended account's Mac says so and reconnects by itself once the suspension is lifted.

If a reverse proxy in another container or on another host forwards to the relay, set
`TRUSTED_PROXIES` to its address or network range (comma-separated IP addresses and CIDR ranges,
for example `172.18.0.0/16`). The relay believes the client address in `X-Forwarded-For` only from
those proxies and from a proxy on the same machine. Behind a reverse proxy, publish the relay's
port on `127.0.0.1` only (or use a private Docker network), so nothing reaches it around the proxy.

## Security

Report vulnerabilities privately; see [SECURITY.md](../SECURITY.md). The threat model (what is
protected, from whom, and which risks are accepted) is in [docs/threat-model.md](threat-model.md);
how Latchkey follows current best practice is in [docs/best-practices.md](best-practices.md).
Every deploy first passes `make -C relay security`: known vulnerabilities in the relay's code and
dependencies (govulncheck, OSV-Scanner) and in the Mac app's Sparkle, leaked secrets (gitleaks),
static analysis of the Go and Swift code with Latchkey's own rules (Semgrep), and the shell
scripts (ShellCheck).
