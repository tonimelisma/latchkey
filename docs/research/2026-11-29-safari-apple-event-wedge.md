# Why Safari stopped answering Latchkey's Apple Events (2026-11-29)

Four problem reports of 2026-11-29 (Mac app 0.8.266, Mac unlocked) said Safari answered nothing
for minutes: `sign_in_again`, `browser_look tabs` and calls in Claude's Safari tabs all timed
out, and relaunching Safari helped for about a minute. Latchkey's log had only "The Automation
check for com.apple.Safari didn't answer within 25.0 seconds" lines, and nothing for the
earliest failures. This note is what macOS's own log on that Mac showed, what is known about the
calls involved, and what Latchkey changes because of it (FR-493 to FR-495, FR-673; ADR 0210).

## 1. What macOS's log showed

Read on the reporting Mac the same day with `log show` (read only; no Apple Event was sent to its
Safari). Times are from the moment the lid closed (T).

| Time | What happened |
|---|---|
| T−27 min | Latchkey's last script to Safari before the lid closed ended; no `osascript` ran again until T+5 min 40 s, so no script of Latchkey's was in flight when Safari stopped. |
| T | loginwindow: "Clamshell state changed: closed=1", then "clamshell closed, but screen is not locked. Ignoring". powerd: sleep stays disabled (keep-awake). Only the built-in display existed; it went dark. |
| T | coreauthd: "Lid is closed", "Clamshell is preventing the use of internal Touch ID", and it posted LocalAuthentication's environment-changed notification. |
| T+0.06 s | Safari: "Creating LAContext" on a background thread; coreauthd created the context 40 ms later. Safari's main thread logged its last line (the camera became "suspended"). |
| T+0.6 s to T+4 s | Safari, WebKit's display link: "pending main thread dispatch stuck for 0.5s, forcing dispatch", every half second. |
| T+3 s | `sign_in_again`: Latchkey's Automation check (`AEDeterminePermissionToAutomateTarget`) for Safari began, and didn't answer in 25 s. Two `browser_look tabs` calls after it, the same. |
| T+2 min | Safari's LAContext call finally returned "created" (coreauthd had answered at T+0.1 s), then "Touch ID is not available in closed clamshell mode". |
| T+4 min 26 s | Safari's main thread logged again for the first time (a memory pressure notice). |
| T+5 min 25 s | Safari was quit and opened again (lid still closed). Its first tab list answered in 4.8 s. |
| T+6 min 25 s | The new Safari's main thread logged its last line for 3 min 44 s. The next Automation check, at T+6 min 27 s, didn't answer. |
| T+10 min 9 s | The display went to sleep and the Mac locked itself. The new Safari's main thread resumed in the same second. |

Through all of it Safari's process used about 0.1% of a core, and every WebContent process 0%:
the main thread was waiting, not working. `appleeventsd` logged no connection from Latchkey for
the hung checks: they never got past waiting on Safari. The system's memory pressure was at
"warning" for the whole hour.

So the condition was: **the lid closed, the Mac kept awake (Latchkey's keep-awake) and not
locked, and no display on**. From the lid closing until the display slept and the Mac locked
itself (10 minutes later), Safari's main thread was mostly stopped, and with it every Apple
Event to Safari, Latchkey's Automation check included. Relaunching Safari helped only until its
main thread stopped again. What its main thread waited on can't be seen from outside: Safari is a
platform binary, so `sample` and `spindump` need root or SIP changes, and macOS writes a hang
report only when someone uses the stuck app.

The earliest failures (a background tab of Claude's, while the owner browsed with the lid open,
about 30 minutes earlier) left too little: macOS had already dropped most of that period's
default-level lines, and Latchkey 0.8.266 logged nothing for them. Latchkey since 0.8.270 logs a
browser call's steps when it takes over 5 s (FR-492), and this increment adds the Mac's state
(FR-494).

## 2. What is known about the calls involved

Read 2026-11-29. "Unconfirmed" means no primary source was found.

**`AEDeterminePermissionToAutomateTarget`** (the check `OSAScriptRunner` makes before each
script, FR-623).
- The SDK header (`AE.framework/Headers/AppleEvents.h`) covers three answers and two warnings:
  - The target must already be running; if it isn't, the call returns `procNotFound` (-600).
  - With `askUserIfNeeded` false and no answer stored yet, it returns -1744; when the user has
    refused, -1743.
  - It is thread-safe, and it may take "arbitrarily long", so it must not be called on the main
    thread.
- Stacks in Apple's developer forums show it waiting on a semaphore inside the lookup of the
  target's Apple Event port (`_AppleEventsLookupApplicationPort`). `AESendMessage` uses the same
  lookup.
  - https://developer.apple.com/forums/thread/116079 and /thread/666528: it hangs even with
    `askUserIfNeeded` false, at random, until reboot.
  - Apple DTS called that "clearly a bug" (FB8919870).
  - A second report has it hanging for an app that was relaunched with no windows, until the app
    is activated (FB9126429).
- PopClip worked around the same hang with a background thread and a timeout
  (https://pilotmoon.com/blog/2019/09/28/known-issue-popclip-may-hang-when-activating-search).
  `Permissions.automation` already does that.
- Unconfirmed: whether the wait is on the target's main thread, on `appleeventsd` or on `tccd`.
  Here `appleeventsd` logged nothing for the hung checks while Safari's main thread was stopped,
  and the check answered again once that thread ran. So in this case it was Safari.

**Safari's scripting.**
- `do JavaScript` is handled on Safari's main run loop. In
  https://developer.apple.com/forums/thread/679233 a sample of Safari showed the handler blocked
  there for about 10 s while Safari waited for Web Inspector to attach.
- In practice a Cocoa app handles Apple Events one at a time on its main run loop unless it
  suspends one (NSAppleEventManager's documentation). So parallel `osascript` processes queue
  behind Safari's main thread, and a stopped main thread stops all of them.
  - No source says Apple Events to one app are strictly serialized.
  - `appleeventsd` throttling is unconfirmed.
- AppleScript's `with timeout` is the client's limit only: at the end the script stops with -1712,
  and the Language Guide says AppleScript "does not cancel the operation". Safari still runs an
  event that timed out.
- A page's `alert`, `confirm`, `prompt` and `beforeunload` messages to Safari are synchronous from
  the page's WebContent process (`WebPageProxy.messages.in`, `WebChromeClient.cpp` in WebKit).
  - While one is open, scripts in that tab, and in tabs sharing its process, wait.
  - Safari's main thread keeps running (https://bugs.webkit.org/show_bug.cgi?id=155925).
  - So a dialog explains one tab not answering (FR-432), not all of Safari.

**Background tabs.**
- WebKit suspends a background WebContent process after 4 minutes.
  - At memory pressure "warning" or above, it suspends after 10 s. That is the "WebContent
    processes will continue suspending aggressively" line this Mac logged all hour
    (`WebProcessPool.cpp`; https://bugs.webkit.org/show_bug.cgi?id=281702).
- `WebPageProxy::runJavaScriptInFrameInScriptWorld` takes a foreground activity on the page's
  process before it sends the script, so a suspended tab is woken, not waited on. Unconfirmed: that
  Safari's `do JavaScript` takes this path.

**The lid closed with no display on.**
- WebKit logs "pending main thread dispatch stuck" from its display-link thread when the UI
  process's main thread hasn't run a dispatched block for 500 ms
  (`RemoteLayerTreeDrawingAreaProxyMac.mm`). So the display link still fired; Safari's main
  thread was the one stopped.
- LocalAuthentication answers -4, "Touch ID is not available in closed clamshell mode", as this
  Mac's log showed. Safari stopped offering Touch ID with the lid closed in 14.1
  (https://bugs.webkit.org/show_bug.cgi?id=225233).
- No public report was found of Safari's main thread stopping with the lid closed and no display
  on.

**Telling from outside that an app hangs.**
- An app is "not responding" when WindowServer can't deliver events to its main run loop (Apple
  DTS, https://developer.apple.com/forums/thread/759411). No public API reads that state (DTS,
  /thread/765190). The practical probe is timing a harmless request.
- `/usr/bin/sample` carries `com.apple.system-task-ports.read`, so sampling Safari as the same user
  may work, but this wasn't tried: Latchkey doesn't run it on the owner's Safari.
- `spindump` needs root.

## 3. What Latchkey did that made it worse

- Every call waited the Automation check's whole 25 s, though the previous call's check had
  already gone unanswered: three calls in a row cost 78 s and said nothing new.
- Each timed-out check left a thread blocked inside `AEDeterminePermissionToAutomateTarget`:
  `Deadline.first` stops waiting, but the blocking call can't be interrupted. Enough of them would
  use up the threads of GCD's global queue.
- The state line and the problem report said "unlocked" and nothing about the lid. The Mac's
  state sent to the relay had `lid_closed`, read only when the power source changed, and the
  relay never showed it.
- `browser_look tabs` lists tabs from Safari's own window and tab properties (no page script),
  then finds Claude's picked tab again with a script in its page (the tab survey, up to 10 s per
  tab). A page that didn't answer could take the whole list past its limit.

## 4. What changes (ADR 0210)

- FR-493: one Automation check per app at a time; a call while one is in flight shares it, and a
  call after that check went past its limit answers at once with how long it has gone
  unanswered. When the check finally answers, Latchkey's log says after how long.
- FR-494: a hung check's log line says the Mac's state (lid, displays on, locked, memory
  pressure, Safari's process and how long it has run), and the answer to Claude says when the
  lid is closed.
- FR-495: the tab list waits at most 5 s to find Claude's tab again, and otherwise answers
  without marking it.
- FR-673: the Mac's state line and a problem report say "lid closed"; the Mac reads the lid with
  every state it sends and logs each change.

Not changed: whether Latchkey should stop sending Apple Events to Safari while the lid is closed
and no display is on, as it already treats a locked Mac (FR-430). One evening's log shows Safari
stopped then, but also that a relaunched Safari answered for a minute with the lid closed. The
next occurrence's log line (FR-494) shows the state each time, and with the lid closed every
answer is logged with the state too (FR-494a, ADR 0223); the decision waits for one run with and
without an external display ([#21](https://github.com/tonimelisma/latchkey/issues/21)).
