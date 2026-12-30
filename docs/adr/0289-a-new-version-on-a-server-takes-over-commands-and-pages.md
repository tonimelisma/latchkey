# 0289. A new version on a server takes over commands and pages

- Status: accepted
- Date: 2026-12-30
- Amends: [0123](0123-install-updates-uninstall.md), [0274](0274-servers-check-every-5-minutes-and-wait-for-commands.md)

## Decision

1. For an update the Linux program replaces itself in place (`execve`) instead of exiting. The process, its children, its control
   group and the open files it names stay, so commands run on, and so does Chromium. systemd sees no restart.
2. What only the program's memory held goes to the new version as JSON in a file in memory: the jobs with their output, and for
   the browser its process, pages, results of ended scripts and the values to blank out.
3. The state has a format number. The running version asks the new one for its number before it hands over, and restarts the old
   way when the two differ. A change to the state that an older version can't read raises the number.
4. Latchkey's own pipes stand between Chromium and chromedp in both directions. For the hand-over it detaches every session and
   reads up to the last answer, so no message is cut in two; the new version attaches to the same tabs.
5. A script in a page, a question a page asks and a file on its way from a page are waited for: their results come over the
   connection that ends.

## Why

The restart stopped every command, so an update waited for a server to be idle. One that always runs something got its updates a
day late, and then lost what ran.

## Alternatives

- A process of its own for each command, which outlives the program: a second program to update and to keep in step, for every command.
- systemd's store of file descriptors: keeps the open files, but the commands' exit codes go to the parent process, which ends.
- Waiting for commands as before: never ends on a server that always runs one.
- Handing running scripts over too: the new version would have to speak for connections chromedp made, for something that mostly
  ends by itself.

## Consequences

- The first update to a version with this still restarts the old way, since the version before it can't hand over.
- After a hand-over the pause between a script's page loads and the records of pages closed before start anew.
- Chromium is no longer killed by the kernel when the program is (`Pdeathsig` follows a thread, and `execve` ends threads). It ends
  when its pipe closes, and systemd stops the whole control group.

## Confirmation

`TestAnUpdateLeavesCommandsRunning`, `TestCommandsGoOnWhenTheNewVersionDoesntStart`, `TestAnUpdateLeavesPagesOpen`, and the
end-to-end check `browser`, where the service goes over to another version under systemd.
