# 0274. A server checks for updates every 5 minutes and waits for running commands

- Status: accepted
- Date: 2026-12-28

## Decision

A Linux server looks for a new release every 5 minutes (decided by the maintainer, 2026-12-28), first 5
minutes after it starts. It installs one only while no command runs and nothing a command was asked to
keep still runs, and asks again after the download, just before the restart. A release waits 24 hours at
most; then it is installed whatever runs. `latchkey update` installs at once, as before.

## Why

A daily check left servers up to a day behind the Mac app and the relay. A check is one request to
GitHub, which answers 60 an hour to an address without a sign-in; 12 an hour leaves room for
several servers behind one address.

The update restarts the service, and systemd stops everything in its control group, so every running
command ends with it. With releases found within minutes, that would happen at each release. While a
release waits, the server asks itself every second whether commands run, not GitHub: a busy server's
gaps are shorter than 5 minutes. The limit keeps a server that is never idle from staying on an old
version, and is no longer than the wait between checks was before.

## Alternatives

- Every hour, as the Mac app: the maintainer chose 5 minutes.
- Commands that outlive the restart (their own systemd units, or `KillMode=process`): their terminals,
  output and leases live in the program, so a new one couldn't read or stop them.
- The relay telling servers of a release: a new message for what one small request does.
