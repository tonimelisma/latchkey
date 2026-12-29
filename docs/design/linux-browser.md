# The browser on a Linux server: design

GOVERNS: `linux/internal/browser/`, `linux/internal/logins/`, `linux/cmd/latchkey/browser.go`, `relay/internal/hub/logins.go`

What it must do: [requirements/linux-browser.md](../requirements/linux-browser.md). Why it is built
this way: [ADR 0252](../adr/0252-the-browser-runs-in-the-linux-program.md),
[ADR 0258](../adr/0258-latchkey-uses-a-browser-the-server-has-and-installs-none.md),
[ADR 0247](../adr/0247-the-browser-container-is-driven-with-chromedp.md) and
[ADR 0248](../adr/0248-the-mac-sends-its-sign-ins-to-the-browser-container.md).

## Parts

- **`latchkey browser on|off`** (`linux/cmd/latchkey/browser.go`): on starts the server's
  browsers until one works and says which, pairs again if this pairing's approval didn't cover the passwords (`takes_logins` in
  `settings.json`), and saves the setting, which the service follows.
- **The browser** (`linux/internal/browser/`): part of the service. It starts Chromium with no screen at the
  first page, drives it through a pipe (no port is open), and starts it again after a crash.
- **Its files**, in `~/.local/share/latchkey/`: Chromium's profile (`browser/`) with the session cookies
  (`browser/latchkey-sessions.json`), and the owner's sign-ins (`logins/list.json`). Both
  folders can hold secrets in any file, so Files refuses them whole.

## Turning it on and off

A new pairing gets a new key and device ID. Once it is approved, the program saves both, and only then
says goodbye for the old pairing, which makes the relay remove it. Until the approval nothing changes, and
what the owner changed meanwhile, such as a pause, stays. The service sees the new device ID within a second,
in the middle of a long wait too, or when the relay ends the old connection, and connects again at once: the way the old
pairing ended says nothing about the new one, so the new key stays. The name is free again when the
old pairing is gone, so the service holds the new one back until then (`connect_after` in `settings.json`, 20 s at most), or the
relay would call the server "homeserver 2".

The profile's folder names the pairing it belongs to (`latchkey-pairing`). Before each connection the service
compares it: what another pairing left may be another account's, so Chromium ends, and the sign-ins and the
profile go. Only the service does this, because only it knows whether Chromium runs and when the last
list of the old connection was written.

The setting is part of the hello (the feature `logins`), so a change of it connects again. Before each
connection with the browser off, the service stops Chromium and deletes `logins/`; so a list that
crossed the change, or a change made while the service didn't run, leaves nothing. The command deletes them too, for when the service doesn't run. The profile stays.

## Which Chromium

Google Chrome (`google-chrome-stable` or `google-chrome`), then `chromium`, in `/usr/bin`, where the system's packages put them. Not the `PATH`: the
owner's shell and the service have different ones. Ubuntu's own `chromium` isn't there: it is a snap, and a
snap can't open the hidden folders of a home folder. The first that starts is used: `browser on` tries them as
the service does, each once with an empty profile, and says which works. Latchkey installs none; when there is none it says what
the owner can install.

Chrome 142+ is started headless with a configured virtual screen (`--screen-info`: 1920×1080, desktop,
work area for a panel) and the same 1280×900 window. The User-Agent is the reduced desktop Chrome string for
the installed browser's own major version, so HTTP and JavaScript do not say `HeadlessChrome`; Chromium keeps
its own Client Hints. Chrome treats its debugging pipe as automation and sets `navigator.webdriver`; Latchkey
keeps the pipe (no TCP port) and disables the Blink automation runtime feature. Element references live in the
isolated page world, not in the page's DOM attributes.

The system's package manager updates the program. A running Chromium doesn't notice, so each new page compares the program's
file with the one that was started, and starts anew when it changed and no page was used for 10
minutes.

Its tools have the Mac's names, except `browser_check`, which the Mac doesn't have, so the relay offers one tool for both kinds of machine, and the AI names the machine when both are online.

## How a page is read

`page.js` runs in a JavaScript world of Latchkey's own (`Page.createIsolatedWorld`), which shares the
page's document and none of its functions. Its reading part is the Mac's
(`macos/App/Browser/PageScripts.swift`); a fix to one goes into the other. References (`e12`) live in
maps in that private world (reference to element and element to reference), so they last until the
element or document goes and the page never sees an attribute. A frame's number is its document's, so a reference ends with that.

A frame of another site runs in a process of its own (a target of its own to Chromium); a frame of
another host of the same site runs in the page's process but can't be read from it either. Both are
read on their own and listed as `f1e3`. `joined` in `page.js` asks each frame whether the document
around it can read it, so nothing is listed twice.

A page can draw controls in a closed shadow root, which no script can look into, also not from a world of its
own. Chromium lists them (`DOM.getDocument`), so before each read `closed.go` hands page.js every closed root, at
most 200 a page, and page.js keeps them by the element each is on
([ADR 0269](../adr/0269-the-linux-browser-reads-closed-shadow-roots.md)). This part is the server's alone. When it
fails, the page is read without them and the log says so; the answer too when the document is longer than `maxMessage` or has more of them.

## How a page is used

Clicks and keys go to the page's top target at a place in its view; Chromium finds the frame there,
as for a person's mouse. A place in a frame is its place in the frame plus the frame's own place, added
up. After an action the page is read once it has loaded and stayed the same for half a second, at most
10 seconds; the answer says when it was still changing.

Chromium answers nothing about a page while a dialog waits, so each step ends when one opens.

Before each character the element's document must still have the keyboard: a page can take it back from
a frame, and the rest would go into a field the AI didn't name. Before each key, the page's document or one it can read must
have it. Chromium is asked each time for a closed part of the element that has it (`inside`), as the page can have made one since it was read,
and whether that element shows a page of its own: an object, an embed or an iframe by another name does too.

page.js in a frame can't see what the pages around it draw over it, so `around` asks at the same place in each of them, through the
prototypes' own getters: a form's fields hide the form's plain properties. How
see-through the frame is comes from what it is drawn in, slots included. The
click is made all the same, and the answer says what got it.

A site's request for a passkey opens a window of Chromium's own. With no screen nobody sees it, and it takes the keyboard from the page
until the request ends. So each page has passkeys emulated (`WebAuthn.enable`) with no authenticator: no window
opens, and the request ends at the site's own time limit. An emulated authenticator would refuse at once, but would also let a
site make a passkey that is lost with the page. Emulating the focus instead (`Emulation.setFocusEmulationEnabled`) makes the page
say it has the keyboard while the keys still go to the window (tried 2026-12-28).

Each page keeps a record for problem reports (`record.go`, [ADR 0275](../adr/0275-a-servers-page-record-comes-from-events-and-an-isolated-world.md)):
requests from Chromium's network events, which chromedp has on anyway, and clicks and keys from listeners in Latchkey's own world of
the document it acts in. The same record tells which requests still wait, so an answer says that instead of "the page may not have
taken the click".

Chromium answers nothing about a page on its way to an address that hasn't answered. Its events still come, so the answer names
the address instead of waiting for the page.

A window's question stops the page that opened it too, as both often run in one process. So a page's windows are taken over before the page is
read, and the question names the window's page. chromedp's connection to a window is a row of steps that this process must answer, and it answers
none while a question waits. So Chromium holds every new tab for a moment (`waitForDebuggerOnStart`), until a window that a page opened has a second connection,
its guard, which needs only Chromium's main process (`windows.go`). All the window's questions and their answers go through the guard, and a waiting
question doesn't hold up the call while chromedp's connection waits for the answer. Only the connection that holds a tab can let it go, and
chromedp can't send over one it didn't make. So Latchkey has a line of its own to the browser, with the protocol's older kind of session
(`Target.sendMessageToTarget`), and sends whole messages over it. When the line can't be made nothing is held, and the questions come over chromedp's connection.

## Scripts that go on

A script runs on the page's own time (`jobs.go`, [ADR 0279](../adr/0279-a-script-goes-on-after-the-answer-and-a-page-is-shown-once.md)).
4 seconds before its call ends, the page is asked something small. A page that answers only has a script that waits: it goes on, and the page's list of scripts (`runs`) keeps
its end for `browser_check`, which doesn't take the page's turn. One that doesn't answer is held in a loop, so Chromium is told to stop what runs. The same is
asked when a later call to the page gets no answer. Chromium ends the wait for a script's value when its document goes, which is told as such.

For an app that takes tasks, `ongoing` makes the script a task ([ADR 0280](../adr/0280-long-work-is-an-mcp-task.md)), which ends with the script or with a question
of the page. Each question about it counts as use of the page (`touch`).

A script may come with a pause (`pace.go`, [ADR 0284](../adr/0284-latchkey-keeps-the-pause-between-a-scripts-pages.md)). From then until the page's document
goes, Chromium holds each document, `fetch` and `XMLHttpRequest` (its `Fetch` domain) and says who asked. A line of the asking code without an address
is the AI's script, since the page's own code has one. A `fetch` without any line, as a Promise calls it, counts as the script's too, and so does one
of which Chromium doesn't say within 2 seconds who asked. What comes from a worker has no number in Chromium's message and goes on at once.
The script's requests wait in one line for each site (registrable domain), shared by all pages. The pause counts from when the last page had come, or 30 seconds after it was let
go. A redirect is part of the same page. An address opened in a tab starts the pause of its site too, but is never held.
What the script gives up leaves the line. When the document goes, what is still held is broken off before Chromium stops holding, or it would all go out at once.
A script with a pause has ended when it has asked for nothing more for 300 ms after its last value, so a loop that it doesn't await is still seen as running.
A save also has Chromium hold answers, and Chromium has one list of what to hold for each page, so `intercept` alone sets it.

With `save_as` a script saves as it goes (`keep.go`, [ADR 0285](../adr/0285-a-script-saves-what-it-gathers-to-a-file.md)). It runs as the body of a function that gets
`save` and `progress`; Latchkey holds the object that has what was saved, which the page cannot find, and takes from it each second and once more at the script's end. A line stays in the page until Latchkey says that it has it. The page can change what every script uses, so what comes from it is bounded in Go. `keeping` blanks
each line, writes it, and stops saving when Files may no longer write, at 500 MB, or when the disk refuses. `soFar` is what `browser_check` and the task say meanwhile
(`Ongoing.Now`), and `Ongoing.Left` is in the task's file, for the result after a stop of Latchkey.

`show` keeps the page's last text (`latest`) and, after an action, only names a page that reads the same.

## Saving and uploading files

Chromium saves into a folder of Latchkey's own (`saves.go`), under a name of its own, and tells of each
save. Which page began it comes from the frame, or from the page that opened the tab when a link opened one
for the file. It goes to Downloads, by rename to a free name, only when an action of the AI's brought it, no
frame of another site did, and Files may write; else Chromium is told to stop and the part is deleted. What one
page and all pages together may save is limited in number, size and time.

An upload (`upload.go`) sets the files of a file field, or drops them on another element, as a person would.
The paths go through the same check as `files_read`, so a file Files refuses can't leave by a page.

## What it can reach

Any http or https address the computer can: the web, and also that computer's own network. That is
what lets it use a router's or a home server's page. It reaches services that listen only on the server itself, too.

## Sessions

Chromium writes only cookies with an end date to its profile. The others are read over the pipe
after each call and at the end, and given back at the next start. `SingletonLock` in the profile names
the computer that made it, so it is removed before each start: nothing else uses the profile, and a server
can get another name.

## The owner's sign-ins

The Mac app holds them already (one export, one Touch ID). They travel in two messages
([agent protocol](contracts/agent-protocol.md), "Sign-ins for a Linux server's browser"):

1. The server asks for sign-ins when it is paired with the browser on, and the page where the owner types its code says
   so; the relay remembers that approval (`devices.takes_logins`). The server and the
   Mac say `logins` in their hello's features. Whichever connects second, the relay finds the other and
   sends the Mac `logins_wanted`.
2. The Mac answers with `logins`: the time of the last export or removal, and the whole list. On that
   connection it sends again after each export or removal.
3. The relay passes the list to every server of the account with the browser on and forgets it.
4. The server writes `logins/list.json` (this user's own, not encrypted), unless the list it holds is
   newer: two messages can cross, and an account can have two Macs.

Removing the sign-ins on the Mac leaves an empty list with its time, so a server that was offline
still learns of it. A Mac that never held any sends nothing, so it can't empty a server filled by
another Mac. Turning Sign-in off on the Mac, pausing it or uninstalling the app changes nothing on the
server; removing the server from the account deletes its file, also when it was offline then: the
relay then no longer knows it (4001), and it takes that as removed. A wrong guess costs nothing, since
the Mac sends the list again. A held list dated in the future (a Mac's clock was wrong) stops no newer
one. Pairing the server again deletes the file and the browser's profile, with the sites it is signed in
to: they may be another account's. A list over the protocol's 4 MiB is not sent, and the Mac's activity log says so.

`logins_fill` follows the Mac's rules ([login-tools](contracts/login-tools.md)). What differs is how:

- **Where it may go** is decided from Chromium's own record of the frames' addresses, from the field up
  to the page: each must be https and on the saved site (the same registered domain by the Public
  Suffix List; for a shared host such as `github.io`, that very host).
- **Typing** is one script in Latchkey's world. Before each character it checks the site, the kind of
  the field and that the field has the focus, so nothing a page does can put a character elsewhere.
  Keys sent with the mouse's channel would go wherever the page had moved the keyboard.
- **Emptying** happens before the page is read for the answer, and waits while the page keeps the pressed
  button turned off ([ADR 0277](../adr/0277-what-was-typed-stays-while-the-page-works.md)). When a dialog or the time limit comes
  first, the next call empties it before it reads. A page that is left is emptied as it goes, since
  Chromium may keep it for Back.
- **Hiding**: what was typed is blanked out of every answer (a password as long as the program runs, a code for 10
  minutes), so a page that shows it back shows the AI dots: however an address, HTML or a script writes
  its characters, and also a piece of it (4 characters or more) beside a cut, which every answer marks
  with "…". A page that has it in any text or field gives no screenshot, by Chromium's own snapshot of the
  page (a script couldn't see a closed shadow root); so does one Latchkey can't look into whole. A page can still tell the AI a password in a
  way no pattern finds (reversed, or drawn as a picture); only the site it belongs to has it to tell. A script of the
  AI's in that page can do the same, as on the Mac ([ADR 0265](../adr/0265-the-ai-runs-scripts-in-the-linux-browsers-pages.md)).

## Scripts and long clicks

`browser_act` action `script` (`script.go`) runs the AI's code with `Runtime.evaluate` in the page's own world, so it
reaches the page's variables, in the mode of the developer tools' console: `await` works at the top, and a second
script may declare the same names again. Code with a `return` is first read by V8 inside `if (false) { … }`, which runs none of
it; "Illegal return statement" there makes it the body of an async function. Nothing a page throws can have it run again.
It is stopped 4 seconds before the call's own limit; when the page doesn't answer then, a loop holds it, and
`Runtime.terminateExecution` ends that. The result is at most 20,000 characters and goes through the same blanking as every
answer. Chromium sends a text whole, however long, so `pipe.go` stands between it and chromedp: `passOn` holds at most 32 MB of a message
and passes on an error in place of a longer answer, which `script` tells as a value too long to be read. chromedp makes the pipe;
`between` puts its own under the same file number just before Chromium starts.

`hold` keeps the mouse button down between the press and the release. When a dialog or the time limit cuts it
short, the button is let go outside the page, so the element takes no click for it: at once, or after the dialog's answer, since a page
that asks something takes no mouse.

## The sandbox

Chromium's sandbox makes user namespaces, or uses its setuid helper where the system refuses them. Debian's
package brings the helper, and Ubuntu's AppArmor has a rule for Google Chrome's own place, so both start with
no setting changed. Without a sandbox Chromium doesn't start; the program never passes `--no-sandbox`.

## Who can read the sign-ins

Files refuses `logins/` and the profile. Anything else that runs as the owner can read them, the AI's
Shell included, which the relay's approval page says, and so can a page that breaks out of Chromium's
sandbox; [how-it-works](../how-it-works.md#add-a-browser-that-works-while-your-mac-is-off) tells of both. An owner who
doesn't want that turns Shell off and Files to read-only or off (a changed shell profile runs as the owner at
the next login), or gives the browser a server of its own.

## Tests

`linux/internal/browser/browser_test.go` drives a real Chrome against pages on this computer.
`go run ./cmd/e2e browser` in `relay/` installs the program and Debian's Chromium on a server with
systemd (in a test container) against a private relay, with a pretend Mac
that hands over sign-ins and a shop that asks for them over https; `-open <address>`
also prints what the AI would see of a real site.
