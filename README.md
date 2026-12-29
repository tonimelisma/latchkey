# Latchkey

**Let your AI use your Mac, wherever you are.**

Ask your AI on your phone to add eggs to your grocery note, find what Sarah said about Saturday, or
read the PDF sitting in your Downloads. It happens on your Mac at home, even with the lid closed
and nothing set up on your router. If your Mac is asleep, your AI tells you right away.

**Free and open source** · Mac with Apple silicon (M1 or newer), macOS 26 or later · Linux servers too

<img src="docs/images/phone-chat.svg" width="300" alt="A phone chat: asked to find the lease PDF on the Mac, your AI answers from the MacBook at home that the lease ends on August 31, 2027, with notice due by July 2, 2027.">

## What Latchkey does

Latchkey is a small menu bar app for your Mac. It connects your Mac to the AI service you use,
so your AI can work with what's on your Mac from your phone, the web, or a desktop app. It works with
any AI service that supports MCP connectors:

- **Notes:** find and read your notes; create notes; change plain notes.
- **Messages:** find and read conversations; send texts and files; delete one message (your AI
  does this for a sign-in code text it has used).
- **Mail:** find and read recent emails in Apple Mail, and mark one read and archive it (for
  when your AI has no email tool of its own, such as a sign-in code sent by email); nothing is
  written or sent.
- **WhatsApp:** find and read chats (from WhatsApp for Mac).
- **Calendar and Reminders:** see, add, change, and delete events and reminders; answer and send
  invitations.
- **Contacts, location, and maps:** look people up, add or change contacts, find places and
  directions. A card with a note is changed through the Contacts app, started hidden in the
  background and quit again (macOS lets only Apple's apps change such a card directly), so
  setup asks once to let Latchkey control Contacts. When your AI says where to look, it gets only places within 50 km of there.
- **Files:** find, read (including PDFs and pictures), write, move, and trash files. AI apps
  that can move whole files get them as they are, up to 2 GB, and can put files on your machine; some
  can't do that yet for a connector you add yourself.
- **Command line:** run commands, as you, never as administrator, including builds with
  Xcode's and Swift's tools, and an app's tests when your AI says it will open apps (the tests
  then run outside the command's limits on where it may write, as an opened app does).
- **Safari and the web:** open pages and read, click, type, upload, and download, in a hidden
  browser of Latchkey's own that works in the background where you don't see it; when you ask
  to watch, your AI opens the page in a background Safari tab of its own instead (your real
  sign-in; you click the tab to watch). A file a page offers to save while your AI works in it
  (a "Download" button) goes to your Downloads folder, as in Safari; a page can't save one on
  its own. In a long search, your AI can save each thing it finds to a file there right away,
  and say how far it is. And your AI reads and acts in your own Safari tabs when you ask.
  In its hidden browser, your AI's clicks (also long ones, for a "press and hold" button), typing,
  keys and hover are a real mouse's and
  keyboard's, the way a person uses a page, but only inside that hidden window: never your
  screen, your pointer, or your other apps. Your AI sees what a person would click, also boxes a
  page doesn't mark as buttons (like a "One / Two" choice), and which one is selected, and
  what shows in another site's part of the page (like an embedded button), which it can click
  and type into there. It
  doesn't open a list's menu, a colour panel, or a calendar there (it chooses or types the value
  instead), and doesn't copy or paste (that would use your clipboard). In your own Safari tabs
  its clicks and typing are a script's, which most pages take, so nothing reaches the window
  you may be using.
  Your AI's Safari tabs close when your AI is done with them, after 30 minutes unused, or when
  Latchkey quits; your own tabs stay. Your AI keeps at most 10 pages open; when all 10 are open,
  the one unused longest makes way for a new one once nobody has used it for 5 minutes. Two
  chats working in your Safari tabs at once take turns, so one chat's click never lands in the
  tab another chat picked.
- **Signing in:** your AI signs in on its own pages the way you would, reading each page and
  pressing its buttons itself; Latchkey only types your saved user name, password, or a
  verification code into the field your AI names, presses the button your AI names right after,
  and empties what it typed. In its hidden browser it types key by key as a keyboard does, and
  stops if the page moves the cursor out of that field. Your AI never sees a password or a code from Passwords, only the
  list of sites and user names, and Latchkey never decides whether a sign-in worked: your AI reads the page.
  The passwords and codes come from Apple's Passwords. Latchkey keeps its copy on your Mac, and
  sends it nowhere unless you add [a browser that works while your Mac is
  off](docs/how-it-works.md#add-a-browser-that-works-while-your-mac-is-off), which gets the same copy;
  you hand it over with one Touch ID (Latchkey's menu → Export Passwords to Latchkey…), and
  again whenever you want it to have newer ones: the menu says how old its copy is. The exported file is deleted as soon as
  Latchkey has read it, and an export that stops leaves no file behind. It types only on the
  site a password was saved for, a password only into a password field, never on another site's
  page, and never in your own Safari tabs. For a site it has your password for, Latchkey's own
  browser keeps its own sign-in instead of copying Safari's, locked or unlocked, so your Safari
  stays signed in; it keeps that sign-in on your Mac (in its Keychain, out of your AI's reach)
  across restarts. When a site's sign-in doesn't work in that hidden browser but would in
  Safari, that is a bug in Latchkey: while the Mac is unlocked, your AI can move such a page into
  a background Safari tab of its own and sign in there, and sends a problem report; while it is
  locked, your AI tells you the site needs
  the Mac unlocked. A verification code from Passwords is typed by Latchkey; a code a site texts
  or emails you, your AI reads itself (from Messages, from its own email tool, or from Apple Mail
  with the Mail tools), waits for as long as it likes, types it with Latchkey, and then deletes
  that text (through Messages' window in the background, the one exception to "never in your
  way" here) or archives that email. Being compared on many sites, two more ways for such a
  code: Latchkey finds the site's newest code in your texts or email itself and types it
  without your AI seeing it, or types your AI's code only if a recent text or email from that site
  holds it; either way Latchkey then deletes that text or archives that email. Neither reads
  anything while Messages or Mail is Off in Latchkey's settings. Not yet: passkeys.
- **The screen:** take a picture of it, and control the computer when you ask. Without the
  pointer, your AI can press an app's buttons and pick a row in its lists or sidebar (in Finder's
  sidebar, that opens the folder).

Your Mac never has to accept connections from the internet: Latchkey reaches out to a small
service of yours online, the relay, and your AI talks to the relay. You decide which of these
your AI may use, one by one.

> **Latchkey is in testing.** [Download Latchkey](https://github.com/tonimelisma/latchkey/releases/latest/download/Latchkey.dmg)
> for a Mac with Apple silicon and macOS 26 or later. It isn't notarized by Apple yet, so macOS
> asks once per version: see step 1.

## Get started

1. **Install Latchkey on your Mac.** [Download it](https://github.com/tonimelisma/latchkey/releases/latest/download/Latchkey.dmg),
   open the download, and drag Latchkey to Applications. The first time you open it, macOS says
   it can't check the app: click **Done**, open **System Settings → Privacy & Security**, scroll
   down, click **Open Anyway** next to Latchkey, and confirm. After that it opens like any app.
   Latchkey's menu tells you when a newer version is out (download it the same way).
2. **Let your AI set it up with you** (about 20 minutes; needs an AI app that can run commands on
   your Mac). In Latchkey's first setup step, click **Copy Request**. Paste it into that app and press
   Return. Your AI builds your relay, a small always-on service on the internet where your AI and
   your Mac meet, and walks you through the rest one click at a time:
   - sign in to Google Cloud and add a card (Google asks for one; the relay stays within its
     free tier, and Google emails you if anything ever costs more than $1);
   - create your relay account on a page your AI opens, with a code your AI gives you, and save a
     passkey with Touch ID; then connect Latchkey to it;
   - allow macOS's permissions, so macOS never stops your AI to ask while you're away (you can
     turn any ability off later);
   - connect your AI: in your AI service's settings, add a custom connector with the address your
     AI gives you; on the Latchkey page that opens, use Touch ID and click **Allow**.
3. **Ask your AI something about your Mac**, from your phone or anywhere.

Already have a relay? Paste its address in Latchkey's first setup step and click Connect;
Latchkey's last step, **Connect your AI**, shows you the rest, and keeps reminding you until your AI is
connected. By hand: in your AI service's settings, find where it adds a custom connector or MCP
server, name it Latchkey, and paste your relay's address with `/mcp` right after it (no space), like
`https://relay.example.com/mcp`.

[Every step in detail](docs/how-it-works.md#setting-up-the-mac-app-in-detail).

## What you can ask

- "What's on my calendar tomorrow? Text Sam that I'll be late."
- "Find the lease PDF and tell me when it ends."
- "What did the family WhatsApp group decide about Saturday?"
- "How much disk space is free? Is my backup still running?"
- "Check my order status on that site I'm signed in to."
- "Add milk to my shopping list and remind me at 6."

Your AI can use your Notes, Messages, WhatsApp (reading), Calendar, Reminders, Contacts, files,
Safari, the command line, location and maps, and the screen, but only what you turn on. In
Apple Mail it finds, reads and archives recent emails; for writing and sending, your mail provider's
own connector does better.

## What works when

Latchkey never gets in your way. While you're at the Mac, it doesn't bring windows to the front,
doesn't take over an app you might be using, and doesn't move your pointer or type into your
apps. It works in the background instead.

- **Even while the Mac is locked** (lid open or closed): files and the command line; Notes
  (find, read, create, and change plain notes); Messages (find, read, and send to a person or an
  existing conversation; a message your AI deletes goes at the next unlock); Mail (find and read
  recent emails; one your AI archives is archived at the next unlock); WhatsApp (find and read); Calendar (everything, including invitations);
  Reminders (create, change, complete, delete); Contacts; location and maps; web pages your AI
  opens itself. While the Mac is locked those open in a hidden browser of Latchkey's own with a
  copy of your Safari sign-ins. **That copy can sign you out in Safari:** a shop's site
  renews its sign-in when the copy uses it, and the one Safari holds stops working, so you may
  have to sign in again there after unlocking. Once you unlock, that browser drops its copy.
  Sites Latchkey has your password for are the exception: it signs in to them itself and copies
  nothing, so Safari stays signed in. Each page has a short name, so two
  chats never load over each other's pages. When a page in
  that browser asks to confirm something ("Remove item?"), your AI is shown the question and
  answers it; if it doesn't within 5 minutes, the page gets Cancel. Every answer says which
  browser it came from, and every answer from the Mac says whether it is locked or unlocked.
- **Only while the Mac is unlocked:** pages you asked to watch, which open in a background tab of
  your AI's at the end of your front Safari window, with your real sign-in, so nothing is copied
  and nothing signs you out (your front tab stays in front). Every other page opens in
  Latchkey's hidden browser, which while unlocked takes none of your Safari sign-ins (so Safari
  stays signed in): your AI signs in there with a password Latchkey has saved, or moves the page
  into a Safari tab of its own when the site needs your Safari sign-in; your own Safari tabs (your AI reads
  and acts in them in the background when you ask; Safari mostly stops answering while the Mac
  is locked, and was seen to stop with the lid closed and no display on even before the Mac
  locked itself; once it hasn't answered, your AI hears so at once, and every answer from the Mac
  says when the lid is closed); looking at the screen; computer control; handing your sign-ins over from
  Passwords (you click Export, and approve with Touch ID).
- **Computer control is the one exception to "never in your way":** it uses the real mouse and
  keyboard, so you'll see it. It's there for when you ask your AI to use the computer. Exporting
  your sign-ins also brings Passwords forward for a few seconds, only because you clicked
  Export.
- **Not offered, because it would need an app's window while you might be using it:** changing
  notes that have checklists, links, or pictures; Messages' reactions, inline replies, edits,
  new groups; sending WhatsApp messages; setting flags, tags, subtasks, or sections in Reminders.

## You stay in charge

- **You choose what your AI can do.** Each ability is Off, Read only, or Read & write. One that's
  off doesn't exist as far as your AI knows.
- **You approve every AI app** that connects, and can remove any of them later.
- **You can limit who connects.** On your relay's account page, allow only the AI services you pick
  (those that publish their addresses are listed) and your own IP addresses or ranges.
- **You hear about every change to your account.** The relay emails you whenever a machine is
  connected, an AI app is allowed, or your account is recovered, with the time and the IP
  address it came from, so if it wasn't you, you know at once and can remove it.
- **You see everything your AI did**, with a notification for every change; a run of
  Terminal commands shows one for all of them.
- **You can pause your AI in one click** from the menu bar.
- **A full record of everything, kept for good.** Your Mac, each Linux server, and the relay
  each keep every call your AI made, with what it asked and everything it got back (screenshots
  included), in files of one day each that nothing ever rewrites or deletes. Your Mac's are
  encrypted, the relay's are encrypted and go when you delete your account, and you can
  export them all in one shape, to run evals over everything that happened.
- **Your AI can report what didn't work, if you want.** Off unless you turn on "Share Problem
  Reports with Latchkey's Developer" in Latchkey's settings. Then, whenever something your AI did
  through Latchkey didn't fully work, your AI writes a report, and your relay sends it with
  everything from that chat: each of its Latchkey calls with the answer (which can include text
  from your messages, emails, files and web pages), Latchkey's logs from that time on the relay
  and on the machines involved, and each web page the chat used (its address, its source with
  every field's value blanked, its requests and errors, whether it was drawing, and a screenshot
  of a page in Latchkey's own browser). Passwords, codes and cookie values are always left out,
  and machine names, your email address and the relay's address are replaced. Latchkey's own
  browser keeps that record of each page in memory only, from a hidden place the page can't see,
  and drops it 30 minutes after the page closes (at once when you pause your AI or turn the
  browser off), so a report filed after your AI closed its pages still has them. Reports are encrypted so only Latchkey's developer can read
  them, up to 5 MB each. Nothing is kept on your side, and you can turn it off at any time.
  Someone running their own relay can block forwarding reports from it.
- **It never interrupts you.** What your AI does on your Mac happens in the background, except
  computer control, which you'll see.
- **Nothing is left behind.** What your AI starts is cleaned up when it's done.

## Also

- **[Linux servers](docs/how-it-works.md#add-a-linux-server):** add a home server, a Raspberry
  Pi, or a rented server with one command.
- **[A browser for when your Mac is off](docs/how-it-works.md#add-a-browser-that-works-while-your-mac-is-off):**
  turn it on on any Linux server you added, and your AI opens and uses websites there.
- **[Run your own relay](docs/self-hosting.md):** on Google Cloud with your AI's help, or
  anywhere that runs a container.
- **[How it works](docs/how-it-works.md):** what runs where, every tool, privacy in detail.
- **[Security](SECURITY.md):** report a problem privately; the
  [threat model](docs/threat-model.md) says what is protected and how.
- **[Build from source and contribute](docs/development.md).**

Apache-2.0. Made by Toni Melisma.
