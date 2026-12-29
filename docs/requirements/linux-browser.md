# The browser on a Linux server: requirements

Spec 017. The how is in [the design](../design/linux-browser.md).
Each requirement is one `- **ID**` item ending `[verified]` (a test carries
`Validates: <ID>`) or `unverified: <why>`.

Status: approved by the maintainer 2026-12-25; in the Linux program instead of a container since
2026-12-26 ([ADR 0252](../adr/0252-the-browser-runs-in-the-linux-program.md)).
Scope: a paired Linux server whose owner turns the browser on lets the AI use the web with the server's
own Chromium, also while the Mac is off.
Out of scope (decided 2026-12-25): encrypting the sign-ins, choosing which of them the server gets,
signing in with passkeys and a live view.

## Problem

The AI's browser is in the Mac app, so with the Mac off or away there is no browser. A server is always
on.

## User stories

1. Given my Mac is off, when I ask the AI to look something up on a site, then it opens the site in
   the server's browser and reads it.
2. Given a site's sign-in form is in another site's frame, then the AI can fill it.
3. Given the server restarts or Latchkey updates itself, then the browser is still signed in.
4. Given my Mac is off, when a site asks for my password, then the AI has it typed without seeing it.
5. Given I changed a password and exported it on my Mac, then the server uses the new one.
6. Given I turn the browser on on another server, then it has my passwords without my touching the Mac.
7. Given I turn the browser off, then my passwords are gone from the server.

## Requirements

- **FR-1700** When the AI opens a page, the answer shall give the page's name, its text, and its
  links, buttons and fields, each with a reference. [verified]
- **FR-1701** The AI shall be able to click, type, choose, press keys, hover and scroll by those
  references, as a real mouse and keyboard do, and get the page as it is afterwards. [verified]
- **FR-1702** Controls in a frame the page itself can't read shall be listed with whose frame it is,
  and be usable like the page's own; a frame the page can read shall be listed once. [verified]
- **FR-1703** Typing shall replace what the field holds; a date or colour field shall be set. [verified]
- **FR-1704** An alert shall be dismissed and told; a confirm or prompt shall wait for the AI's
  answer, or get the one the AI gave in advance, and Cancel after 5 minutes. [verified]
- **FR-1705** A tab that a page opens shall be another page of the AI's, named in the answer. [verified]
- **FR-1706** Only http and https addresses shall open, so no page shows the server's own files. [verified]
- **FR-1707** Signed-in sessions shall stay across a restart, those a browser forgets when it closes
  too. [verified]
- **FR-1708** Every call shall be answered within its 30 seconds, and Chromium shall start again
  after a crash. [verified]
- **FR-1709** A Linux server shall offer the browser only after its owner turned it on there, with
  `latchkey browser on` or `latchkey install --browser`, and approved that on the relay's page; one
  that isn't approved shall change nothing, what the owner changed while it waited shall stay, and the approval's pairing shall take the old one's
  place under the same name. [verified]
- **FR-1710** The browser shall be the Chromium or Google Chrome installed from the system's packages,
  never a snap. Turning the browser on shall start those that are there, one after the other, until one works,
  and say which it is and its version; the service shall use that one too. When there is none, or none starts,
  turning the browser on shall say so and change nothing. [verified]
- **FR-1711** Chromium's own sandbox shall be on. [verified]
- **FR-1712** When the system has updated Chromium, the next page the AI opens shall start the new one,
  unless a page was used in the last 10 minutes. [verified]
- **FR-1713** Latchkey shall install no browser or other software on the server for its browser, and change none of
  the server's package settings; it shall say what the owner can install. [verified]

### The owner's sign-ins

- **FR-1720** When a Linux server with the browser on and a Mac of the same account are both online, whichever came
  first, the relay shall ask the Mac for its sign-ins, and the Mac shall send every one it holds. A Mac
  that wasn't asked on its present connection shall send none. [verified]
- **FR-1721** After each export and each removal on the Mac, the servers with the browser on shall get the new list; one
  that was offline, or whose Mac was, shall get it when both are next online. [verified]
- **FR-1722** Sign-ins shall reach only Linux servers of the same account with the browser on: no other server, no
  other Mac, no other account. A machine shall be one only if its pairing request said so and the page
  where the owner approved it told them that it gets their passwords, as the email about it shall too.
  The relay shall refuse them from anything but a Mac. [verified]
- **FR-1723** The relay shall neither store nor log a sign-in, and the server's logs shall say only
  how many came. [verified]
- **FR-1724** A list shall replace the one the server holds, whole, unless that one is newer. A
  server removed from the account shall delete its list, one that was offline then at its next
  connection. One that is paired again shall start without the list and without signed-in sites. [verified]
- **FR-1725** `logins_find` shall list sites and user names, never a password or code. What
  `logins_fill` types shall be emptied after the press, once the page has had time to read it
  ([FR-1371a](sign-in.md)), and hidden from the AI wherever a page shows
  it, however the page writes it; a page that shows it shall give no screenshot. [verified]
- **FR-1726** A password shall be typed only into a password field, in a page and frames that are all
  https pages of the site it was saved for, and never sent to a plain http address. [verified]
- **FR-1727** A code shall come from the sign-in's own generator, each used once, or be the one the AI
  passes, and shall be typed into a code field or across its boxes. [verified]
- **FR-1728** With several user names for a site, the AI shall be asked which; with no sign-ins,
  the AI shall be told where they come from. [verified]
- **FR-1729** When the browser is turned off, the server shall stop Chromium, delete the sign-ins, also when the
  service doesn't run, and get no more of them; turned on again, it shall get them without a new approval. [verified]
- **FR-1730** Files shall read, list and search neither the sign-ins nor the browser's profile, however the path
  is written. [verified]

### Saving and uploading files (2026-12-26)

- **FR-1740** When the AI's action makes a page save a file, the browser shall put it in the owner's Downloads
  folder under its own name, never over another file, and tell the AI the path and size. [verified]
- **FR-1741** The page shall stay as it was, and a file shall appear only whole; one that is too large, takes too
  long or breaks off shall leave nothing, and the AI shall be told. [verified]
- **FR-1742** A page shall not save files that no action of the AI's brought, or fill Downloads by itself;
  the AI shall be told of a save that was stopped. [verified]
- **FR-1743** The browser shall save files only while Files may write, and shall stop a running save when the
  owner turns that off. [verified]
- **FR-1745** While Files may write, the AI shall be able to save the picture that a look at the page gives as a
  file in Downloads, named after the page, never over another file, as on the Mac (FR-438a); a page that gives
  no picture (FR-1725) gives no file either. [verified]
- **FR-1744** When the AI gives a page a file, the browser shall take only files that Files may read; nothing is
  sent until the page sends it. [verified]

### Scripts and long clicks (2026-12-27)

- **FR-1750** The AI shall be able to run JavaScript in its page, among the page's own scripts, and get its last value
  as text or JSON, or what a Promise gives, and then the page as it is (FR-1768); also where the page forbids `eval`. A value that
  can't be shown as text shall be told as such, saying that the script ran (as spec 005 FR-463a); one longer than
  32 MB shall not be taken into Latchkey's memory, and the answer shall say that the script ended (fixture `enormous-script-result`). [verified]
- **FR-1751** A script shall run once. Whether it runs as the body of a function (it uses `return` outside one)
  is decided before it runs, from its syntax alone (as spec 005 FR-463). One that holds the page in a
  loop shall be stopped in time to answer the call, and the page shall be usable after it. [verified]
- **FR-1752** While Files may read, the AI may give the script as a file on the server (`code_path`, at most 1 MB of
  UTF-8) that Files may read, instead of its text. [verified]
- **FR-1753** The AI may keep the mouse button pressed for 1 to 15 seconds with a click (`hold`), as on the
  Mac; a hold cut short shall let the button go away from the element. [verified]
- **FR-1754** When a page draws a link, button or field in a closed shadow root, which no script can look into, the
  browser shall list it with a reference like the page's others, also in a frame, and the AI's actions shall work on
  it. When the page's document is too large to look for them all (over 32 MB, or more than 200), the answer shall say so (fixture
  `closed-parts-of-a-large-page`). [verified]

### What the Mac's tests showed (2026-12-28)

- **FR-1755** When a click changes nothing that the AI is shown of the page, the answer shall say so and what to try
  next, as on the Mac (spec 005). [verified]
- **FR-1756** When something of the pages around a frame is drawn over the place clicked in it, or the frame is
  see-through, the answer shall say so. [verified]
- **FR-1757** While the AI holds the mouse button, the browser shall let it go, away from the element, once the
  document that took the press is gone, and say so. [verified]
- **FR-1758** Once a page moves the keyboard into another site's frame, the browser shall press no more of the keys the
  AI meant for the page, and say how many it pressed; the Enter after a typed text too. [verified]
- **FR-1759** When a page is on its way to an address that doesn't answer, the answer shall come within the time a page gets to
  settle, and name the address. [verified]

### What a sign-in on a server showed (2026-12-28)

- **FR-1760** When a site asks for a passkey, the browser shall open no window for it, so that the page keeps the
  keyboard; the site's request ends as on a computer without a passkey. [verified]
- **FR-1761** The AI shall be able to give the keys to press as a list, as on the Mac, or as one text. [verified]
- **FR-1762** `logins_find` shall number sign-ins that have the same site and user name and differ in the password or
  the code generator, with each one's title, and list one that differs in nothing else once. `logins_fill` shall type the
  password or code of the one whose number the AI gives, say which it typed, and ask for the number when it gives none. The Mac's
  tools shall do the same. [verified]
- **FR-1763** When an action's requests to the site, or a page's own documents, have no answer yet as the browser answers the AI, it shall name
  up to three of them with how long each has waited, and tell the AI to look again; it shall not say then that the page may
  not have taken the click. [verified]
- **FR-1764** When an element doesn't take the keyboard, the browser shall say what has it. [verified]

### What a long run on a server showed (2026-12-28)

- **FR-1765** When a script hasn't ended by the time its call must be answered and the page still answers, the browser shall let it go on in the
  page, to its end, and say so; other calls shall work in the page meanwhile. One that holds the page up later shall be
  stopped, and the AI told. [verified]
- **FR-1766** `browser_check` shall give the result or the failure of the scripts left running in a page, waiting for the
  next end for as long as the AI asks, 180 seconds at most; it shall say which still run and for how long, and what the page asks.
  A result shall be given again until another script begins in the page. [verified]
- **FR-1767** While a script runs in a page that was used in the last hour, the browser shall not close the page for a new one or
  end for an update of Chromium, and Latchkey's own update shall wait as for a command. [verified]
- **FR-1768** After an action, a page that is exactly as the last answer showed it shall be named only, with how to see it again;
  `browser_look` shall always show it. [verified]
- **FR-1769** When the AI gives a script a pause, the browser shall hold back each page that the script asks a site for, by `fetch`,
  `XMLHttpRequest` or in a frame, until that pause has passed since the site's last page came in any of the browser's pages, a random time between the
  least and the most the AI named; what the page itself asks for shall go on at once. Such a script shall have ended only when the pages it
  asked for have too, what it gives up shall take no pause, and the answer shall say how many pages it got and the pause that was kept. [verified]

### Long searches (maintainer 2026-12-29: "Build all three")

- **FR-1770** When the AI names a file with a script (`save_as`), the browser shall make that file in the owner's Downloads folder, never
  over another, and add what the script gives to `save` to it within a second, a line of JSON each, while the script runs. The file shall
  stay as it is when the script fails, its page goes or Latchkey stops; one that nothing was saved to shall be removed. What Latchkey typed
  for the AI shall be blanked in it. It shall be saved only while Files may write, 500 MB at most, and the AI told when not all was saved. [verified]
- **FR-1771** While such a script runs, `browser_check` and its task shall say how much it has saved, where and when last, and what the
  script itself says of how far it is (`progress`); its result shall say how much it saved. A page that saves shall count as in use. [verified]
- **FR-1772** When a script has ended while a request to the page's site that was sent since it began has no answer yet, the answer shall say that what
  a script doesn't await isn't followed. [verified]

## Success criteria

- **SC-1701** Through the relay, the AI signs in with a form in another site's frame, and after a
  restart of the server the browser is still signed in. [verified]
- **SC-1702** With the Mac off, the AI signs in to a site whose form is in a frame, with a password
  changed on the Mac after the server had the old one. [verified]
- **SC-1703** A newly installed server gets the list, and signs in, without a new export. [verified]
