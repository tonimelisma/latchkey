# 0192. Decision log: several machines and Linux servers

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-10-31 to 2026-11-15 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
several machines and Linux servers, whose current behavior is in [the multi-host requirements](../requirements/multi-host.md). Each row keeps its alias `DL-NNN`, its
position in the log, and the date it was decided; code and docs that cited "decisions.md,
<date>" find the row here by its date.

## Decision drivers

- Every decision in one place, an ADR, with nothing lost from the log.
- The behavior each decision produced is stated in the requirements; these rows say when and why.

## Considered options

### One ADR per area, the rows unchanged

- Good: nothing reworded or lost; a reader finds an area's history in one file.
- Bad: an entry is a row, not a full MADR record.
- Failure modes: none for running code; a row whose "Where" names a file that later moved still
  names its old place.

### One ADR per row

- Good: one decision per file.
- Bad: about 425 files of one sentence each, most restating a requirement.
- Failure modes: the index becomes unreadable.

## Decision

One ADR per area, the rows unchanged, in the log's order:

| Alias | Date | Decision | Where |
|---|---|---|---|
| DL-193 | 2026-10-31 | Several machines per account (Macs and Linux servers), all behind one connector; pairing another machine adds it (replaces the 2026-10-19 one-Mac and 2026-10-20 replace rows; built 2026-11-01) | spec 010 FR-1001, FR-1003 |
| DL-194 | 2026-10-31 | Shared tools appear once and take a machine name; left out, the only online machine offering the tool runs it, otherwise the answer lists the machines | spec 010 FR-1004, FR-1005 |
| DL-195 | 2026-10-31 | Linux servers first get Shell and Files only, as on the Mac; no machine status tools, no service, container, package, process, or network tools | spec 010 |
| DL-196 | 2026-10-31 | The Linux server program is written in Go; runs on 64-bit Linux with systemd, Intel and Arm, tested on Ubuntu and Debian; runs as the Owner's own account | spec 010 FR-1020, FR-1021 |
| DL-197 | 2026-10-31 | A server pairs by showing a link and short code that the Owner approves in any browser; its Shell and Files are switched on the server only (command and settings file), never from the relay | spec 010 FR-1022, FR-1024 |
| DL-198 | 2026-10-31 | On a server commands may use sudo; sudo never waits for a password and says how to allow it; no write fence there (it blocks sudo), leftovers still stopped and scratch removed | spec 010 FR-1031, FR-1032 |
| DL-199 | 2026-10-31 | On a server deleting a file deletes it for good; activity is logged on the server and in the relay's audit, with no notifications; a machine's name is its own name, renamable on the machine | spec 010 FR-1042, FR-1050, FR-1002 |
| DL-200 | 2026-10-31 | A machine can be removed on the machine and on the relay's account page; a new server starts with Shell On and Files Read & write, no question at setup | spec 010 FR-1011, FR-1024 |
| DL-201 | 2026-10-31 | A server installs with one command from a signed release, updates itself daily after checking the signature, and goes back if the new version doesn't connect; one command uninstalls | spec 010 FR-1026, FR-1027 |
| DL-204 | 2026-10-31 | A tool Macs and servers both offer is one tool whose description has an "On a Mac" and an "On a Linux server" part (only the kinds paired); options one kind lacks are marked; the argument is named machine; a relay tool machines lists the machines; every answer's state line is followed by the other machines | spec 010 plan D2, D5, D6 |
| DL-206 | 2026-10-31 | Linux side tested in a Debian container with systemd on this Mac and live on the maintainer's Google VM; server releases signed with Latchkey's own Ed25519 key (private half in .env and the login keychain) | spec 010 plan D12, D14 |
| DL-207 | 2026-11-01 | Security review fixes: the pairing code is typed, never carried in a link; only Macs list and remove Claude apps; one Unicode case-folding comparison of machine names; Shell off refuses commands starting at that moment; a release's signature covers its version and architecture | spec 010 FR-1022, FR-1029, FR-1034, research.md |
| DL-208 | 2026-11-01 | install links ~/.local/bin/latchkey, so the command is found in a new login shell (found missing by the end-to-end check) | spec 010 FR-1028 |
| DL-270 | 2026-11-03 | Linux servers offer `latchkey_log` too, same arguments and answer as the Mac's, always offered: from the server's activity log's events, each recorded with the words Claude may see (never calls, commands, call IDs, paths, network or relay addresses; raw errors described by kind, else only their type, never their message), not from the systemd journal (free text with the relay's address; readable by the Owner only with persistent storage); disconnects, failures to connect, and failed update checks now recorded as events | ("fix everything, properly"), spec 010 FR-1052 to FR-1056, plan D15, research.md |
| DL-271 | 2026-11-04 | Claude's `machines` list shows each machine's Latchkey version beside its OS version ("Latchkey 0.8.109, macOS 26.1"), as last reported when it connected; relay only | ("Yes, add it"), spec 010 FR-1006, plan D6 |
| DL-274 | 2026-11-04 | Release tags are named for their program: `mac-<x.y.z>` and `linux-<x.y.z>` (renames `v…` and `server-v…`; the Mac tags were renamed, Linux releases up to `server-v0.1.4` keep their names and the updater reads both) | (picked `mac-0.8.113 / linux-0.1.3`), `scripts/release-tag.sh`, spec 010 contracts/server-program.md |
| DL-312 | 2026-11-15 | A Linux server's trace: daily plain files only the Owner's account can read, arguments and results in full; the old single file kept and still read | ("Relay encrypted, Linux plain", "Keep everything"), spec 010 FR-1057 to FR-1059 |

## Consequences

New decisions get their own ADR; these tables take no new rows. A row replaced later says so in
its own text or in the ADR that replaced it.

## Confirmation

`script/process-check` checks the rows' cited paths and links with every other doc; the
requirements each row names carry their own tests.

## Retirement proof

None needed: this is the record. A row is retired by a new ADR that says it replaces `DL-NNN`.

## Reversal plan

None: the record stays.
