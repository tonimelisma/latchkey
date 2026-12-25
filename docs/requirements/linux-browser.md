# The browser container: requirements

Spec 017. The how is in [the design](../design/linux-browser.md).
Each requirement is one `- **ID**` item ending `[verified]` (a test carries
`Validates: <ID>`) or `unverified: <why>`.

Status: approved by the maintainer 2026-12-25.
Scope: one container with the Linux program and Chromium, paired with the relay as a machine of its
own, that lets Claude use the web while the Mac is off.
Out of scope (decided 2026-12-25): encrypting the sign-ins, choosing which of them the container gets, Shell and Files in the container, passkeys, a live view, uploads,
downloads and scripts in its pages, and a browser on servers set up with `install.sh`.

## Problem

Claude's browser is in the Mac app, so with the Mac off or away there is no browser. The computer
that runs the relay is always on.

## User stories

1. Given my Mac is off, when I ask Claude to look something up on a site, then it opens the site in
   the container's browser and reads it.
2. Given a site's sign-in form is in another site's frame, then Claude can fill it.
3. Given I replace the container with a newer one, then it is still paired and signed in.

4. Given my Mac is off, when a site asks for my password, then Claude has it typed without seeing it.
5. Given I changed a password and exported it on my Mac, then the container uses the new one.
6. Given I start a new container, then it has my passwords without my touching the Mac.

## Requirements

- **FR-1700** When Claude opens a page, the answer shall give the page's name, its text, and its
  links, buttons and fields, each with a reference. [verified]
- **FR-1701** Claude shall be able to click, type, choose, press keys, hover and scroll by those
  references, as a real mouse and keyboard do, and get the page as it is afterwards. [verified]
- **FR-1702** Controls in a frame the page itself can't read shall be listed with whose frame it is,
  and be usable like the page's own; a frame the page can read shall be listed once. [verified]
- **FR-1703** Typing shall replace what the field holds; a date or colour field shall be set. [verified]
- **FR-1704** An alert shall be dismissed and told; a confirm or prompt shall wait for Claude's
  answer, or get the one Claude gave in advance, and Cancel after 5 minutes. [verified]
- **FR-1705** A tab that a page opens shall be another page of Claude's, named in the answer. [verified]
- **FR-1706** Only http and https addresses shall open, so no page shows the container's own files. [verified]
- **FR-1707** Signed-in sessions shall stay across a restart, those a browser forgets when it closes
  too. [verified]
- **FR-1708** Every call shall be answered within its 30 seconds, and Chromium shall start again
  after a crash. [verified]
- **FR-1709** The container shall offer the browser and neither Shell nor Files; a Linux server set
  up with `install.sh` shall offer no browser. [verified]
- **FR-1710** At its first start the container shall print a code that pairs it, and a new container
  on the same volume shall stay paired. [verified]
- **FR-1711** Chromium's own sandbox shall be on. [verified]
- **FR-1712** The image shall be checked end to end before it is published, built for Intel and Arm,
  and built again every week for Chromium's security fixes. [verified]

### The owner's sign-ins

- **FR-1720** When a browser container and a Mac of the same account are both online, whichever came
  first, the relay shall ask the Mac for its sign-ins, and the Mac shall send every one it holds. A Mac
  that wasn't asked on its present connection shall send none. [verified]
- **FR-1721** After each export and each removal on the Mac, the containers shall get the new list; one
  that was offline, or whose Mac was, shall get it when both are next online. [verified]
- **FR-1722** Sign-ins shall reach only browser containers of the same account: no other Linux server, no
  other Mac, no other account. A machine shall be one only if its pairing request said so and the page
  where the owner approved it told them that it gets their passwords, as the email about it shall too.
  The relay shall refuse them from anything but a Mac. [verified]
- **FR-1723** The relay shall neither store nor log a sign-in, and the container's logs shall say only
  how many came. [verified]
- **FR-1724** A list shall replace the one the container holds, whole, unless that one is newer. A
  container removed from the account shall delete its list, one that was offline then at its next
  connection. One that is paired again shall start without the list and without signed-in sites. [verified]
- **FR-1725** `logins_find` shall list sites and user names, never a password or code. What
  `logins_fill` types shall be emptied after the press, and hidden from Claude wherever a page shows
  it, however the page writes it; a page that shows it shall give no screenshot. [verified]
- **FR-1726** A password shall be typed only into a password field, in a page and frames that are all
  https pages of the site it was saved for, and never sent to a plain http address. [verified]
- **FR-1727** A code shall come from the sign-in's own generator, each used once, or be the one Claude
  passes, and shall be typed into a code field or across its boxes. [verified]
- **FR-1728** With several user names for a site, Claude shall be asked which; with no sign-ins,
  Claude shall be told where they come from. [verified]

## Success criteria

- **SC-1701** Through the relay, Claude signs in with a form in another site's frame, and a new
  container on the same volume is still signed in. [verified]
- **SC-1702** With the Mac off, Claude signs in to a site whose form is in a frame, with a password
  changed on the Mac after the container had the old one. [verified]
- **SC-1703** A brand-new container gets the list, and signs in, without a new export. [verified]
