# The browser container: requirements

Spec 017. The how is in [the design](../design/linux-browser.md).
Each requirement is one `- **ID**` item ending `[verified]` (a test carries
`Validates: <ID>`) or `unverified: <why>`.

Status: approved by the maintainer 2026-12-25.
Scope: one container with the Linux program and Chromium, paired with the relay as a machine of its
own, that lets Claude use the web while the Mac is off.
Out of scope (decided 2026-12-25): Shell and Files in the container, passkeys, a live view, uploads,
downloads and scripts in its pages, and a browser on servers set up with `install.sh`.

## Problem

Claude's browser is in the Mac app, so with the Mac off or away there is no browser. The computer
that runs the relay is always on.

## User stories

1. Given my Mac is off, when I ask Claude to look something up on a site, then it opens the site in
   the container's browser and reads it.
2. Given a site's sign-in form is in another site's frame, then Claude can fill it.
3. Given I replace the container with a newer one, then it is still paired and signed in.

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

## Success criteria

- **SC-1701** Through the relay, Claude signs in with a form in another site's frame, and a new
  container on the same volume is still signed in. [verified]
