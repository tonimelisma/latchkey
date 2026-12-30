# How Latchkey works

The details behind [the README](../README.md): what runs where, what your AI can use, how you stay in control, and how each part is set up.

Latchkey lets your AI use your Mac from the web, a desktop app, or your phone, even when the Mac
sits at home behind a router with the lid closed. It works with any AI service that supports MCP
connectors; so far it has been used only with Claude's apps. From your phone, ask your AI to add
eggs to your grocery note, find what Sarah said about Saturday, send a text, read a PDF in
Downloads, run a command, check a site you're signed in to in Safari, or look at your screen. When
the Mac is asleep or offline, your AI says so right away, and why, instead of hanging.

Linux servers can join too: a home server, a Raspberry Pi, or a rented server, all behind the
same connector. Your AI lists your machines, picks the one you mean, and runs commands or reads
and changes files there.

Free and open source (Apache-2.0). Apple silicon Macs, macOS 26 or later; 64-bit Linux with
systemd (Intel or Arm).

## The parts

```
Your AI (web, desktop, phone) ──HTTPS──▶  Latchkey relay  ◀──outbound WebSocket──  Mac app (menu bar)
                                          (always on)     ◀──outbound WebSocket──  Linux server program
```

- The **Mac app** lives in the menu bar and keeps one outbound connection to the relay. Nothing
  connects in to your Mac: no open ports, no router settings, no tunnels.
- The **Linux server program** is one file, run by systemd as your own account. It too only
  connects out.
- **Several machines, one connector.** Pair as many Macs and servers as you like with one
  account. A tool both kinds offer appears once, with a `machine` argument; your AI's `machines`
  tool lists your machines, whether each is online, and what each offers, and every answer
  names the machine that answered and your other machines.
- The **relay** is the MCP server your AI connects to as a custom connector. It handles sign-in
  (passkeys, no passwords), remembers your Mac's last state, and answers instantly when the Mac
  is away. Your AI asks for your approval every time it connects: Latchkey's Allow page appears on
  each sign-in from an AI app, and nothing is approved silently.
- **Your AI's work leaves nothing behind.** A shell command writes only to its own scratch folder, the folder it
  runs in, Downloads, package caches, and what your AI declares; opening apps, scripting other apps, and
  changing settings work only when your AI declares them; what it leaves running is stopped when it
  finishes unless your AI asks to keep it for a while, however it slipped away; its scratch folder goes to the Trash. Each of
  your AI's web pages (in Latchkey's own hidden browser) closes after 30 minutes unused. The Activity window's Left Behind view lists what was kept, removed,
  and made, and you're notified only of what nobody meant to leave.
- **You decide who can connect.** On your account page, allow only the AI services you pick (those that
  publish their addresses are listed) and your own IP addresses or ranges; every other call is refused.
- **You see who has access.** Latchkey's Settings window and your account page list the AI apps that can use
  your Mac, and you can remove any one of them.
- **You choose what your AI can do.** Each capability has a level in Latchkey's Settings window; a capability that's
  off doesn't exist as far as your AI knows. Most have Off, Read only, and Read & write; Shell, WhatsApp,
  and Location & Maps are Off or On. Your AI sees the tools below from a Mac, plus the relay's `machines`. Latchkey never disturbs the person at the Mac: nothing comes to the front and no app they may be using is driven, except computer control (Constitution IV):

  | Capability | Read only | Read & write adds |
  |---|---|---|
  | Notes | `notes_find`, `notes_read` | `notes_change` (create, append, replace, edit, rename, move between folders, create folders, delete notes or folders to Recently Deleted; notes with checklists, links, or images are read but not changed) |
  | Messages | `messages_find`, `messages_read` (with tapbacks, replies, edits) | `messages_send` (text and files, to a person or an existing conversation; through Messages' scripting, no window) |
  | WhatsApp (WhatsApp for Mac's database; current while that app runs) | `whatsapp_find`, `whatsapp_read` | (nothing: sending was withdrawn on 2026-11-07) |
  | Files | `files_find`, `files_read` (text, PDFs, documents, images) | `files_change` (write, edit, folders, move, copy, Trash) |
  | Shell | | `shell_run`, `shell_check` (long and interactive commands; writes fenced, leftovers removed) |
  | Browser (your AI's pages in Latchkey's own browser with your Safari logins; your Safari tabs when you ask) | `browser_look` | `browser_act` (click, type, script, answer a page's dialog, close a page) |
  | Computer control (while unlocked) | `computer_look` | `computer_act` (mouse, keyboard, apps) |
  | Calendar (every account on the Mac) | `calendar_find` (events, free time) | `calendar_change` (create, move, repeat, delete) |
  | Reminders | `reminders_find` (with flags, tags, subtasks, sections) | `reminders_change` (create, complete, change, delete; new and deleted lists; flags, tags, subtasks, and sections aren't changed) |
  | Contacts | `contacts_find` (cards, photos) | `contacts_change` (create, change, delete; groups and their members) |
  | Location & Maps | `location_read`, `maps_find` (places, directions, travel times) | |

- **You see what your AI did:** a notification for every change and every new AI connection,
  a busy dot while it works, and recent activity in the menu (what was run, read, or opened).
- **You see at a glance whether your AI can reach your Mac:** a solid key in the menu bar when it
  can, a key with a line through it when it can't, and a small mark when paused or when setup
  isn't finished.
- **It stays connected by itself:** after a dropped network, a sleep, or a relay restart, the app
  reconnects on its own and never gives up while it's paired; only one copy of it runs at a time.
- **You hear when a permission goes missing:** if one of Latchkey's macOS permissions or settings
  is turned off later, a notification says which one; click it to turn it back on.
- **You hear when long work is done:** a command that ran for 5 minutes or longer, on this Mac or on one of your
  Linux servers, ends with a notification on your Macs that are online. Your relay passes a server's on and keeps nothing of it.
- **A bad update undoes itself:** Latchkey updates while idle, or when you choose Install in its menu. An update it installs while
  idle keeps the version before. When the new one keeps stopping or
  can't connect although your relay answers, the version before comes back, says so, and waits for the next release.
- **You can pause your AI in one click:** Pause Your AI’s Access in the menu stops everything that
  is running and answers every request with "paused" until you resume, even across restarts.
- **Every answer carries the machine's state**: free disk space, free memory and load on a Mac and a Linux server
  alike, a server's time since its start, and the Mac's own (battery, or "no battery" on a Mac without one, power,
  keep-awake), so your AI can warn you before the Mac sleeps.
- **Keep-awake:** while connected, the app keeps the Mac awake, lid closed included, and lets it
  sleep when the battery reaches 15% or it gets too hot.
- **What is kept:** a full trace of every call (what your AI asked, everything it got back,
  screenshots included, how long it took, which AI app, and your AI's own words for who it was
  and why, like "phone app: plan a trip") is kept on the Mac, on each Linux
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
| <img src="images/setup-connect.png" width="400" alt="The setup window's first step: enter your relay's address and click Connect. Four more steps follow: macOS's questions, System Settings, Safari's setting, and your AI; a sixth, handing over your sign-ins, is optional."> | <img src="images/setup-questions.png" width="400" alt="The second setup step: a checklist of macOS's questions (Notifications, Contacts, Calendars, Reminders, Location, Local network, Notes, Messages, Safari) with an Ask Now button."> |
| **Settings → What Your AI Can Do:** a level for each capability | **Settings → Permissions:** every macOS approval and whether it's given |
| <img src="images/settings-capabilities.png" width="400" alt="The What Your AI Can Do tab: Notes, Messages, Mail, Files, Browser, Computer Control, Calendar, Reminders, and Contacts at Read & Write; WhatsApp, Shell, Sign-in, and Location & Maps On."> | <img src="images/settings-permissions.png" width="400" alt="The Permissions tab: Keep This Mac Awake, Full Disk Access, Notifications, control of Notes, Messages, and Safari, Contacts, Calendars, Reminders, Location, Local Network, Safari JavaScript, Screen Recording, Direct Screen Access, and Accessibility, each Allowed."> |

The pictures are drawn by the Mac app's own views with sample data (`macos/scripts/readme-shots.sh`
redraws them).

## Setting up the Mac app in detail

1. **Install the Mac app.** Download
   [`Latchkey.dmg`](https://github.com/tonimelisma/latchkey/releases/latest/download/Latchkey.dmg),
   open it, drag Latchkey to Applications, and open Latchkey. The setup window has five steps, one
   open at a time.
2. **A relay.** No relay yet? The first step's **Copy Request** gives you a request to paste into an
   AI app that can run commands on your Mac. Your AI then sets up a relay for you on Google Cloud's
   free tier, about 20 minutes, and walks you through every step below ([its
   guide](setup-with-your-ai.md)). To run one yourself, see [self-hosting.md](self-hosting.md).
3. **Connect** (setup step 1). Paste your relay's address and click Connect. Your browser opens:
   sign in with your passkey, or create your account on a new relay, and click Allow.
4. **macOS's permissions** (setup steps 2 to 4). Latchkey asks every macOS question any
   capability can use, whatever you turn on, so macOS never stops to ask while you're away:
   Notifications, Contacts, Calendars, Reminders, Location, Local Network, and control of Notes,
   Messages, and Safari. Then it opens each System Settings page you need, one after
   another: keep-awake, Full Disk Access, Screen Recording, and Accessibility. Last, Safari's
   "Allow JavaScript from Apple Events". You choose later what your AI may actually do, in
   Latchkey's Settings window; the Permissions tab there shows each approval.
5. **Connect your AI** (setup step 5). The step shows the address to add: your relay's address with
   `/mcp` right after it, for example `https://relay.example.com/mcp`. In your AI service's
   settings, find where it adds a custom connector or MCP server, name it Latchkey, and paste the
   address. If it asks how to sign in, choose OAuth. On the Latchkey page that opens, sign in with
   your passkey and click Allow. The step gets a checkmark once your AI is connected; until then the
   menu bar icon keeps its mark and setup opens at start. The step's **Connect Your AI** button
   opens your relay's account page, which has the same steps, and exact ones for some services.
6. **Ask your AI:** "What's in my grocery note?", "What did Sarah say about dinner?", "How much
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
comes back after every reboot, and updates itself, checking each update's signature; running commands
and open pages go on meanwhile. On the
server, `latchkey shell on|off`, `latchkey files off|read|write` and `latchkey browser on|off` ([below](#add-a-browser-that-works-while-your-mac-is-off)) choose what your AI can do
there (Shell on, Files read & write and no browser to start), `latchkey pause` stops everything, `latchkey
activity` shows what your AI did (`latchkey activity export` writes the full trace), and
`latchkey uninstall` removes it all. Commands run in bash
as you; sudo works for what you allowed without a password and otherwise answers at once (it
never waits for one); whatever a command leaves running is stopped when it finishes, sudo's too.
Deleting a file on a server deletes it for good. As on a Mac, your AI can always read
Latchkey's own recent log on the server (connections, settings, pause, updates), never what it
did there, file names, or the relay's address. Details:
[docs/design/contracts/server-program.md](../docs/design/contracts/server-program.md).

## Add a browser that works while your Mac is off

Any Linux server you added can also have a browser of your AI's own. Install Chromium there: on Debian
`sudo apt install chromium`; on Ubuntu, whose own Chromium is a snap that Latchkey can't use, Google
Chrome's .deb package from https://www.google.com/chrome. Then, on the server:

```sh
latchkey browser on
```

It checks the browsers the server has, Chromium first and then Google Chrome, and says which one works and its version.
Latchkey uses what is there: it never installs or updates a browser.

It then shows a code, as when you added the server; type it on your relay's `/link` page, which says that this
server gets your passwords (below). For a new server, add `--browser` to the install line's end and one
code does both. `latchkey browser off` stops the browser and deletes your passwords there. It is a switch: turned on
again, by you or by your AI's Shell, the browser needs no new code. To take the approval back, remove the server on your relay's page.

Your AI can open and read pages there, click (also press and hold), type, choose from lists, answer a page's questions,
run scripts in its pages and look at a picture of the page. It saves files to that server's Downloads folder and gives
pages files, as far as `latchkey files` allows. A script of your AI's there can go on for as long as it takes, such as one that reads a long list with a pause between two pages. Some sites (Reddit and Etsy on 2026-12-25) refuse a browser like this one, and a
site that asks whether you're human may not accept your AI's press there. It can
open whatever that server reaches: a router's page too, and services on the server itself.

It can sign in with your passwords while your Mac is off. If Latchkey on your Mac holds your sign-ins
(its menu: Export Passwords to Latchkey…), it sends all of them to this server as soon as both are
online, and again after each export; you do nothing for another server. Removing them on the Mac
removes them here; turning Sign-in off there, or uninstalling the app, does not. Your AI's browser tools show
it sites and user names, and hides a password it typed from every answer. A script your AI runs in a page could still read
what was typed there, as on your Mac. The sessions it opens are its own, not your Mac's or Safari's.

The passwords pass through your relay, which keeps none of them, and are stored unencrypted in your
home folder on the server, with the browser's open sessions. Files never opens them, but **whatever runs as you
on that server can read them, your AI's Shell too when it is on, and so can whoever runs the relay**. A website
that broke out of Chromium's own sandbox could do there what you can. So turn this on only on a server and
a relay you trust as much as your Mac; `latchkey shell off` with `latchkey files read` (or `off`) keeps your AI's commands away from them.
Removing the machine on your relay's page deletes the passwords from the server when it is next
online.

Pairing the server again, with another account or relay, deletes its passwords and signs the browser out
everywhere.

Your server's own updates keep Chromium safe, so leave automatic security updates on; Google Chrome's come
from Google's package source, which Ubuntu's automatic updates leave out unless you add it.

## Run your own relay

One container with one data volume, behind HTTPS. See
[docs/self-hosting.md](self-hosting.md).

Any AI service can ask for access, and gets it only when you allow it. On your account page you can
limit who can connect to the services you pick and to your own IP addresses; the person running a
relay can limit which apps may ask at all (`ALLOWED_CLIENT_HOSTS`). The relay's signing keys are encrypted on disk under a key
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
