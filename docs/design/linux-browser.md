# The browser container: design

GOVERNS: `linux/internal/browser/`, `linux/internal/logins/`, `linux/browser/`, `relay/internal/hub/logins.go`

What it must do: [requirements/linux-browser.md](../requirements/linux-browser.md). Why it is built
this way: [ADR 0246](../adr/0246-a-browser-container-beside-the-relay.md),
[ADR 0247](../adr/0247-the-browser-container-is-driven-with-chromedp.md) and
[ADR 0248](../adr/0248-the-mac-sends-its-sign-ins-to-the-browser-container.md).

## Parts

- **The image** (`linux/browser/Dockerfile`): Debian with Chromium, the Linux program, and `tini` to
  end the processes Chromium leaves. It runs `latchkey browser` as a user without rights.
- **`latchkey browser`** (`linux/cmd/latchkey/browser.go`): pairs at the first start, sets Shell and
  Files off and Browser on, then runs the same service as a server. It never updates itself: a new
  version is a new image.
- **The browser** (`linux/internal/browser/`): starts Chromium with no screen at the first page,
  drives it through a pipe (no port is open), and starts it again after a crash.
- **The volume** (`/home/latchkey`): the pairing, Chromium's profile, the session cookies
  (`latchkey-sessions.json`), the owner's sign-ins (`logins.json`) and the activity log.

Its four tools have the Mac's names, so the relay offers one tool for both kinds of machine, and Claude names the machine when both are online.

## How a page is read

`page.js` runs in a JavaScript world of Latchkey's own (`Page.createIsolatedWorld`), which shares the
page's document and none of its functions. Its reading part is the Mac's
(`macos/App/Browser/PageScripts.swift`); a fix to one goes into the other. References (`e12`) are
attributes on the elements, so they last until the element goes.

A frame of another site runs in a process of its own (a target of its own to Chromium); a frame of
another host of the same site runs in the page's process but can't be read from it either. Both are
read on their own and listed as `f1e3`. `joined` in `page.js` asks each frame whether the document
around it can read it, so nothing is listed twice.

## How a page is used

Clicks and keys go to the page's top target at a place in its view; Chromium finds the frame there,
as for a person's mouse. A place in a frame is its place in the frame plus the frame's own place, added
up. After an action the page is read once it has loaded and stayed the same for half a second, at most
10 seconds; the answer says when it was still changing.

Chromium answers nothing about a page while a dialog waits, so each step ends when one opens.

Before each character the element's document must still have the keyboard: a page can take it back from
a frame, and the rest would go into a field Claude didn't name.

## What it can reach

Any http or https address the computer can: the web, and also that computer's own network. That is
what lets it use a router's or a home server's page. An owner who wants less gives the container a Docker network with less.

## Sessions

Chromium writes only cookies with an end date to its profile. The others are read over the pipe
after each call and at the end, and given back at the next start. `SingletonLock` in the profile names
the container that made it, so it is removed before each start: nothing else uses the profile.

## The owner's sign-ins

The Mac app holds them already (one export, one Touch ID). They travel in two messages
([agent protocol](contracts/agent-protocol.md), "Sign-ins for a browser container"):

1. The container asks for sign-ins when it is paired, and the page where the owner types its code says
   so; the relay remembers that approval (`devices.takes_logins`). The container and the
   Mac say `logins` in their hello's features. Whichever connects second, the relay finds the other and
   sends the Mac `logins_wanted`.
2. The Mac answers with `logins`: the time of the last export or removal, and the whole list. On that
   connection it sends again after each export or removal.
3. The relay passes the list to every browser container of the account and forgets it.
4. The container writes `logins.json` (this user's own, not encrypted), unless the list it holds is
   newer: two messages can cross, and an account can have two Macs.

Removing the sign-ins on the Mac leaves an empty list with its time, so a container that was offline
still learns of it. A Mac that never held any sends nothing, so it can't empty a container filled by
another Mac. Turning Sign-in off on the Mac, pausing it or uninstalling the app changes nothing in the
container; removing the container from the account deletes its file, also when it was offline then: the
relay then no longer knows it (4001), and it takes that as removed. A wrong guess costs nothing, since
the Mac sends the list again. A held list dated in the future (a Mac's clock was wrong) stops no newer
one. Pairing the container again deletes the file and the browser's profile, with the sites it is signed in
to: they may be another account's. A list over the protocol's 4 MiB is not sent, and the Mac's activity log says so.

`logins_fill` follows the Mac's rules ([login-tools](contracts/login-tools.md)). What differs is how:

- **Where it may go** is decided from Chromium's own record of the frames' addresses, from the field up
  to the page: each must be https and on the saved site (the same registered domain by the Public
  Suffix List; for a shared host such as `github.io`, that very host).
- **Typing** is one script in Latchkey's world. Before each character it checks the site, the kind of
  the field and that the field has the focus, so nothing a page does can put a character elsewhere.
  Keys sent with the mouse's channel would go wherever the page had moved the keyboard.
- **Emptying** happens before the page is read for the answer. When a dialog or the time limit comes
  first, the next call empties it before it reads. A page that is left is emptied as it goes, since
  Chromium may keep it for Back.
- **Hiding**: what was typed is blanked out of every answer (a password as long as the program runs, a code for 10
  minutes), so a page that shows it back shows Claude dots: however an address, HTML or a script writes
  its characters, and also a piece of it (4 characters or more) beside a cut, which every answer marks
  with "…". A page that has it in any text or field gives no screenshot, by Chromium's own snapshot of the
  page (a script couldn't see a closed shadow root); so does one Latchkey can't look into whole. A page can still tell Claude a password in a
  way no pattern finds (reversed, or drawn as a picture); only the site it belongs to has it to tell.

## The sandbox

Chromium's sandbox makes user namespaces, which Docker's default seccomp profile forbids.
`linux/browser/seccomp.json` is that profile plus `clone`, `unshare` and `chroot`. Without it Chromium
doesn't start; the program never passes `--no-sandbox`.

## Tests

`linux/internal/browser/browser_test.go` drives a real Chrome against pages on this computer.
`go run ./cmd/e2e browser` in `relay/` runs the real image against a private relay, with a pretend Mac
that hands over sign-ins and a shop that asks for them over https; `-open <address>`
also prints what Claude would see of a real site.
