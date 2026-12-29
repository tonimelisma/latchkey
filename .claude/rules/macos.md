---
paths:
  - "macos/**"
---

# macOS app rules and gotchas

- `macos/project.yml` is the source of truth for the Xcode project. Edit it and run `xcodegen`;
  never hand-edit the generated `.xcodeproj` (it is gitignored).
- Real Mac app only: Apple-supported APIs and standard approval prompts. No Terminal steps, no
  sudoers edits, no private frameworks where a public API exists (Constitution IV).
- Power assertions (`IOPMAssertion`, `caffeinate`) prevent idle sleep but NOT lid-close sleep.
  Only the root-only `SleepDisabled` setting (`pmset -a disablesleep 1`) does; the helper daemon
  owns it.
- Re-apply and read back `SleepDisabled` on every power-source change and wake; reports say it can
  be lost on Apple silicon when the charger is plugged or unplugged.
- Always restore sleep: on quit, when the helper's client disconnects, and at every helper start.
- Swift 6: a closure written inside a `@MainActor` type (or an actor) and handed to an Apple API
  inherits that isolation, and Swift traps at the closure's first line when the API calls it on
  another thread. Every callback Apple may call off the main thread (ASWebAuthenticationSession
  completion, XPC invalidation/interruption, NSWorkspace completions, NWPathMonitor, URLSession
  ping) must be written `{ @Sendable … }` and hop with `Task { @MainActor in … }`. This crashed
  0.1.0 and 0.1.1 at sign-in; `PairingTests` calls the handler from a background thread.
- An `LSUIElement` app's windows are invisible to the Dock and Cmd-Tab: switch the activation
  policy to `.regular` while a window is open (`WindowPresence`).
- `Bundle(path:)` caches by path; to see what is on disk now, read `Contents/Info.plist`.
- The `SMAppService` helper must be signed with the same identity as the app, or macOS won't run it.
  XPC listener must check the caller's code-signing requirement.
- Not sandboxed (later capabilities need Full Disk Access, Apple Events, Accessibility). Hardened
  runtime on.

- Swift 6 rejects Apple's `kAX…` CFString globals (e.g. `kAXTrustedCheckOptionPrompt`) as shared
  mutable state; use the constant's string value.
- `NSRegularExpression` patterns written as Swift raw strings need ICU escapes (`\x{1B}`), not
  Swift's `\u{1B}`.
- AppleScript sent with `osascript` must compile: `ScriptSyntaxTests` compiles every script with
  `osacompile` (reserved words like `before`/`after` as variable names break a script).
- Shell: `macOS sed` doesn't turn `\n` into a newline in replacements, and `make … | tail` hides a
  failed build; use `set -o pipefail`.
- Scripted edits (Python `str.replace`) must assert the old text is present: after `make fmt`
  rewraps a line, a replace silently does nothing. 0.7.0–0.7.1 shipped without Browser and
  Computer control registered because of this; `everyCapabilityIsRegistered` now guards it.
- Tool results go to the AI as text only: with `structuredContent` present, Claude's apps show it
  instead of the text (live check 2026-10-22: shell output, the Mac state line, and message
  marking all vanished).
- AppleScript variables must not be app terms (`kind` in Messages, `before`/`after` everywhere);
  `osacompile` doesn't catch app terms. Prefix variables (`targetKind`, `theText`).
- Debug and test builds are their own app to macOS (decided 2026-10-25): bundle ID
  `net.melisma.latchkey.dev`, helper `net.melisma.latchkey.dev.helper`, link scheme
  `latchkey-dev`, data folder `Application Support/Latchkey Dev`, shown as "Latchkey Dev". So a
  test copy has its own user defaults, Keychain items, privacy permissions, and helper, and
  doesn't claim `latchkey://`. Why: while both were `net.melisma.latchkey`, an uninstall test
  erased the installed app's pairing, and a leftover Debug build, which carries the
  debugging entitlement, could borrow the installed app's permissions. The names live in
  `Shared/AppIdentity.swift` and, per configuration, in `project.yml` (`LATCHKEY_APP_ID`,
  `LATCHKEY_URL_SCHEME`, `LATCHKEY_DISPLAY_NAME`); never write the identifier as a string
  elsewhere. The Release names (`net.melisma.latchkey`, its `.helper`, `latchkey`, `Latchkey`) must
  never change: the installed app's pairing, log key, settings, and permissions are filed under
  them (`IdentityTests` pins them). A Debug app run by hand needs its own pairing, permissions,
  and helper approval.
- Tests still must never touch real storage: not `UserDefaults.standard`, the Keychain, or
  `DeviceIdentity` (the separate identity is a second fence, not a licence, and a Debug app run
  by hand keeps real data under it). The real `KeychainVault` changes nothing under XCTest;
  pairing tests inject a `MemoryVault`. The Keychain calls themselves are tested only against a
  throwaway service name (`KeychainTests`), never the app's own.
- A test suite that opens web pages (a `LockedBrowser`, `OwnPages` pages) is listed in
  `macos/scripts/page-suites.txt` with a line in `suite-seconds.txt`, so `script/ci` runs it one at a time
  and not beside the unit tests, where a page's events come late.
  `macos/scripts/shard-suites.py check` (run by `scripts/tests/ci_tools_test.sh`) finds a suite
  that makes one in its own declaration; one that opens pages only through another file's
  helper is listed by hand.
- A password search can't ask for all matches together with their data
  (`kSecMatchLimitAll` + `kSecReturnData` is errSecParam, -50). 0.8.4–0.8.7 read the pairing and
  the activity-log key that way, so every restart found neither: the Mac came up unpaired and a
  new log key replaced the old one. Nothing caught it because every test used a stand-in vault
  and the app wasn't restarted after pairing. Count matches without data, then read the one;
  and after any change to stored data, restart the installed app and check it still starts
  paired (`install.sh` prints the start line).
- Never call `NSApp.terminate` from inside a main-queue block (a dispatch source handler,
  `DispatchQueue.main.async`): with `.terminateLater`, AppKit's wait for the reply runs nested in
  that block, the serial main queue never runs again, and the app hangs forever (SIGTERM, 0.8.2).
  Schedule it with `NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)`.
- Moving stored data to a new place must be all or nothing: delete the old copy only after the
  new one is written and read back, and never count a move done when the old data exists but
  couldn't be read. 0.8.4 read the old pairing key with a stricter, prompt-less Keychain query,
  got nothing, marked the move done, and deleted the old settings, so the Mac had to pair again. Read old items the way the old version read them, or, when old data can be
  forged by other programs (user defaults), don't move it at all.
- "Couldn't read it" is not "isn't there" (2026-10-25): never write a Keychain item because a read
  returned nothing. `Keychain.lookup` tells no item from an unreadable one; only "no item" may
  lead to a write (the activity-log key was replaced that way on 2026-10-24). And don't test
  unreadable items against the real Keychain: an item with an access list that trusts no program
  makes macOS show a password prompt on the screen and hangs the test run.

- Text that arrives from the network (client names, hosts) goes into SwiftUI with
  `Text(verbatim:)`, never a string literal with interpolation (those are parsed as Markdown).
- Anything decided at start must not read state that only arrives a moment later. The setup
  window opened on every start until 0.8.12, because "is this Mac paired?" was read from the
  connection's status before the connection had reported (FR-205). Set such state from what is
  stored, then start the asynchronous work. After an install, check that a set-up Mac shows no
  window: `osascript -e 'tell application "System Events" to tell process "Latchkey" to count windows'` is 0.
  (System Events also reports 0 for SwiftUI's Settings and Activity windows when they are open;
  `CGWindowListCopyWindowInfo` is the reliable check.) Permissions can read wrong for a moment at
  launch too (the window opened over a finished setup on 2026-10-27; a new location manager
  reports "not determined" until its first authorization callback). Every permission state is
  done, missing, or not known yet (`SetupStep`); only "missing" opens setup, and a paired Mac
  waits for the unknowns to settle (FR-621). `install.sh` now checks the window count, keep-awake,
  and the helper's version after every install (FR-622) and fails when one is wrong.
- Never pause, disconnect, or turn down capabilities on the installed app for a check: its user's own
  Claude sessions use it (a live Pause test once stalled such a session mid-task).
  Test those in unit tests or `e2e mac`. No `claude -p` live checks (2026-11-23).
- A window chosen in the menu opens with `NSApp.showInFront { … }`: `.regular` first, then activate,
  then open. macOS refuses `NSApp.activate()` from a menu-bar-only app, and the window then opens
  behind the active app's, in neither the Dock nor Cmd-Tab (the Activity window until 2026-12-10).
- Leaving the Dock (`.accessory`) also makes the app no longer the active one, so a window opened right after it lands
  behind. Windows that follow each other with a gap (Sparkle's) need `WindowPresence` told that more are coming.

- The keep-awake helper keeps running across installs: launchd doesn't restart it when the app
  is replaced. Anything it reads from its own file must be read once at start (its team ID for
  the signature check failed with UNIX error 2 after the next install, so it refused every app
  connection: keep-awake was silently off from 2026-10-25 until 0.8.19). Since 0.8.19 it ends
  itself when it sees its program replaced; launchd starts the new one only after its 10-second
  wait, so the app retries every 12 s (up to 5 times). After an install, check
  `pmset -g | grep SleepDisabled` is 1 while keep-awake is on.

- macOS's unified log is not a record: it discards `notice` lines within hours (the audit of
  2026-10-27 found the day's keep-awake, helper, and connection lines already gone). Anything
  that must be kept goes through `EventLog.shared.record(...)` (App/EventLog.swift), which
  writes the macOS line and an event in the encrypted activity log (FR-633); a plain
  `Logger`/`Diagnostics` call alone is only for debugging noise. A state checked every few
  seconds passes through `Changes` first, or the log fills with repeats. A line with the
  relay's address takes `systemLog: false` and its own private `Logger` line.
- A relay closes the connection with 4005 on any message type it doesn't know. No backwards
  compatibility (decided 2026-10-27, one user): deploy the relay before installing an app that
  sends a new message type, and the app needs no fallback for older relays. Tool names are a
  different matter: open chats keep the tool list they started with, so a renamed tool breaks
  them (accepted 2026-11-22; `.claude/rules/tool-design.md`).

- Never block a thread in async code (`Process.waitUntilExit`, a semaphore, `DispatchGroup.wait`):
  Swift runs async code on a small shared pool, and one blocked thread stalls every task
  waiting for one. The Shell self-check's `waitUntilExit` hung the whole test suite at random
  (2026-10-29); end a program with `ShellJobs.end` (kill, then check every 10 ms).
  `Task.detached` is no way out: it runs on the same pool. A blocking Apple call (e.g.
  `AEDeterminePermissionToAutomateTarget`) goes to a GCD queue behind a continuation, like
  `Permissions.automation` (setup views in tests held all 8 threads that way, 2026-11-03).
  Behind a continuation it still has no limit: the check before each Safari script held a locked
  tab list past the relay's 30 s (2026-11-17). Bound such calls with `Deadline.first`.
  `Deadline.first` stops the wait, not the call: an abandoned `AEDeterminePermissionToAutomateTarget`
  keeps its thread until the app answers (minutes, with Safari's main thread stopped by a closed
  lid, 2026-11-29). Ask it only through `AutomationChecks`, which keeps one per app in flight.
- Tests run side by side (`parallelizable` in project.yml, 2026-10-29): a test needs its own
  folders and stand-ins (no shared static state), and a wait for something the system does
  (a process gone, a file event, output arriving) looks repeatedly up to a few seconds instead
  of sleeping a fixed time.

- Real Safari isn't the WebKit view (2026-10-29): a link's, a form's, and back's Navigation API
  `navigate` event fires only after the `do JavaScript` that clicked has returned, often after
  the new page replaced the old one, and after `location.href = …` the next `do JavaScript`
  already runs in the new page. Anything a page script must learn about its own navigation is
  learned in the same run. A stand-in Safari must be timed the same way.
- Never send Apple Events to Safari from the test host (or a Debug build) to try something: it
  is its own app to macOS, its first event opens an Automation prompt, and while that prompt
  waits (behind a locked screen, for ever) Safari answers no window or tab scripting from any
  program, the installed Latchkey included (2026-10-29). No check runs
  against the owner's Safari.

- Nothing but the hello goes on the socket before the welcome: `task` in `RelayConnection`
  is the welcomed connection only. A state update sent while signing in got every start
  refused with 4005 until 0.8.58. And a program started outside Latchkey (another Claude
  session running the app's binary) runs under that program's permissions: never take a
  second copy's "missing" permissions at face value. Only one copy runs (FR-207).

- Safari keeps a closed window for a while as an invisible window with no tabs, under its old id
  (seen 2026-11-15: still listed 10 s after `close`). A check that a window closed looks only at
  visible windows with tabs.

Add new gotchas here as they are discovered.

- A Debug build run by hand is a second app on the Mac, and macOS keeps what it was given: its
  login item, its helper, its privacy permissions, its machine on the account. One registered to
  start at login was taken for the installed app with everything lost (2026-12-19; ADR 0242). A
  development build no longer starts at login, and names itself "Latchkey Dev". Before believing
  the installed app lost a permission, read which app logged it:
  `log show --predicate 'subsystem BEGINSWITH "net.melisma.latchkey"'` shows `.dev` lines apart,
  and `sfltool dumpbtm` lists every login and background item with its path. Under zsh call
  `/usr/bin/log`: `log` alone is the shell's own command.

- Another app's save or open panel runs in a process of its own (`openAndSavePanelService`): keys
  sent to the app alone (`CGEvent.postToPid`) never reach it, and a full path typed into its name
  field is saved in the current folder with each `/` turned into `:`. And never walk a whole window
  through Accessibility to find a dialog: Passwords' window with many items takes over a minute a
  look; look in the window's sheets and non-standard windows (2026-11-21).

- Every step a browser call takes runs inside `CallSteps.step("name")` (FR-492; ADR 0209), with
  a fixed name of Latchkey's own (never a page's text or an address), and `acts: true` when it
  may carry out the AI's action: browser_act's answer at its 27 s limit says "nothing was done"
  from those marks, so an acting step left unmarked makes that answer false. A wait that polls
  is one step with `folded: true`. And a cancelled call is Latchkey's stop: check
  `Task.isCancelled` before calling a failure the app's.
