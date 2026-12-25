# The browser container: design

GOVERNS: `linux/internal/browser/`, `linux/browser/`

What it must do: [requirements/linux-browser.md](../requirements/linux-browser.md). Why it is built
this way: [ADR 0246](../adr/0246-a-browser-container-beside-the-relay.md) and
[ADR 0247](../adr/0247-the-browser-container-is-driven-with-chromedp.md).

## Parts

- **The image** (`linux/browser/Dockerfile`): Debian with Chromium, the Linux program, and `tini` to
  end the processes Chromium leaves. It runs `latchkey browser` as a user without rights.
- **`latchkey browser`** (`linux/cmd/latchkey/browser.go`): pairs at the first start, sets Shell and
  Files off and Browser on, then runs the same service as a server. It never updates itself: a new
  version is a new image.
- **The browser** (`linux/internal/browser/`): starts Chromium with no screen at the first page,
  drives it through a pipe (no port is open), and starts it again after a crash.
- **The volume** (`/home/latchkey`): the pairing, Chromium's profile, the session cookies
  (`latchkey-sessions.json`) and the activity log.

The relay has nothing of its own for it: `browser_look` and `browser_act` have the Mac's names, so the
relay offers one tool for both kinds of machine, and Claude names the machine when both are online.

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
what lets it use a router's or a home server's page. Chromium itself keeps public pages from calling
private addresses. An owner who wants less gives the container a Docker network with less.

## Sessions

Chromium writes only cookies with an end date to its profile. The others are read over the pipe
after each call and at the end, and given back at the next start. `SingletonLock` in the profile names
the container that made it, so it is removed before each start: nothing else uses the profile.

## The sandbox

Chromium's sandbox makes user namespaces, which Docker's default seccomp profile forbids.
`linux/browser/seccomp.json` is that profile plus `clone`, `unshare` and `chroot`. Without it Chromium
doesn't start; the program never passes `--no-sandbox`.

## Tests

`linux/internal/browser/browser_test.go` drives a real Chrome against pages on this computer.
`go run ./cmd/e2e browser` in `relay/` runs the real image against a private relay; `-open <address>`
also prints what Claude would see of a real site.
