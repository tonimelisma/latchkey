# 0200. Decision log: how the repository is worked on

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-10-19 to 2026-11-26 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
how the repository is worked on. Each row keeps its alias `DL-NNN`, its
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
| DL-001 | 2026-10-19 | Product for others from day one; free and open source (MIT or Apache-2.0) | Constitution IX |
| DL-014 | 2026-10-19 | Custom connector URL now; Anthropic connector directory later | spec US1 |
| DL-023 | 2026-10-19 | Relay web access logs kept 30 days | data-model.md |
| DL-024 | 2026-10-19 | Terms and privacy policy deferred; launch blocker | spec open questions |
| DL-025 | 2026-10-19 | Name: Latchkey | README |
| DL-026 | 2026-10-20 | CLAUDE.md slim; status in docs/STATUS.md; decisions here; topic rules in .claude/rules | CLAUDE.md |
| DL-028 | 2026-10-20 | No slash-command skills; the maintainer says "next step" and Claude takes the top item in docs/STATUS.md | CLAUDE.md |
| DL-029 | 2026-10-20 | The maintainer makes every product and engineering choice; Claude asks with AskUserQuestion | CLAUDE.md |
| DL-031 | 2026-10-20 | Build pairing (relay side) before the Mac app; no temporary device registration | plan milestones |
| DL-032 | 2026-10-20 | Plans must hold together; Claude fixes spec-derived gaps instead of asking | CLAUDE.md |
| DL-033 | 2026-10-20 | License: Apache-2.0 | LICENSE, Constitution IX |
| DL-035 | 2026-10-20 | Ask the maintainer about product and significant engineering choices; Claude decides low-level details and records options | CLAUDE.md |
| DL-036 | 2026-10-20 | Automated browser sign-in test in Go with chromedp and a virtual passkey | plan testing strategy, T040 |
| DL-037 | 2026-10-20 | No manual work for the maintainer; Claude runs all checks, including a scripted Claude Code check | CLAUDE.md, plan testing strategy, T023 |
| DL-038 | 2026-10-20 | Public test host for Claude web/Desktop/phone decided at M4 | STATUS open questions |
| DL-041 | 2026-10-20 | Claude drafts all user-facing wording and design, checked against Apple HIG; the maintainer not asked | CLAUDE.md |
| DL-044 | 2026-10-20 | When blocked on the maintainer, build everything around it and list the blocked steps at the end | CLAUDE.md |
| DL-055 | 2026-10-20 | Push after every finished step and fast-forward main | CLAUDE.md |
| DL-075 | 2026-10-22 | No dedicated tools for Calendar, Reminders, Shortcuts, Mail, Photos, or system controls; the remaining scope is files, shell, browser control, computer control | roadmap |
| DL-076 | 2026-10-22 | Research all four remaining capabilities first, ask all questions in one round, then build them straight through without per-spec review stops; the maintainer reviews at the end | CLAUDE.md process step 6 (exception for this run) |
| DL-080 | 2026-10-22 | New capabilities start fully on after the update | specs 003–006 |
| DL-081 | 2026-10-22 | Levels: Files, Browser, Computer control Off / Read only / Read & write; Shell Off / On | specs 003–006 |
| DL-083 | 2026-10-23 | After the best-practices review: opening pages in Safari stays automatic (read-only); sending messages unchanged (no Latchkey-side stop); Shell and Computer control stay on by default | docs/best-practices.md |
| DL-084 | 2026-10-23 | The Mac shows a notification each time a Claude client is given access | agent-protocol notice `client_authorized`, docs/best-practices.md |
| DL-085 | 2026-10-23 | The Mac's activity log stays thorough (full arguments and results, 90 days, on the Mac) | docs/best-practices.md |
| DL-086 | 2026-10-23 | Tools consolidated from 45 to 15: find/read/change (Notes, Messages, Files), run/check (Shell), read/act (Browser), look/act (Computer control) | plans 002–006 D1 |
| DL-088 | 2026-10-23 | The relay's address, server details, and Apple team ID stay out of the repository (gitignored .env, Local.xcconfig, CLAUDE.local.md); history rewritten once and force-pushed to remove them | CLAUDE.md Git |
| DL-091 | 2026-10-23 | End-to-end encryption between Claude and the Mac researched: not possible on custom connectors today (bearer tokens only); options recorded, not decided | docs/best-practices.md §4 |
| DL-094 | 2026-10-23 | No prompt-injection tests or Latchkey-side injection defenses (decided: not a concern with Anthropic models) | docs/best-practices.md §5 |
| DL-096 | 2026-10-23 | Every session or task works in its own worktree; the main checkout stays untouched on main | CLAUDE.md |
| DL-129 | 2026-10-25 | The command guard (which also runs the private-values check before a push) gets 60 seconds instead of 10, so a slow check can't time out and let a push through | .claude/settings.json |
| DL-147 | 2026-10-25 | Finished helper worktrees can't stay behind: the tidy script removes one once its commits are on main and no program runs in it, even while the session that started it is still running; the end-of-turn check names any still on disk; a session leaves its own worktree with the remove override only after checking its commits are on GitHub's main | CLAUDE.md Git and worktrees, scripts/tidy.sh, scripts/loose-ends.sh |
| DL-158 | 2026-10-26 | Spec 007 built straight through without a review stop; the maintainer reviews at the end | CLAUDE.md process step 6 (exception for this run) |
| DL-202 | 2026-10-31 | The Linux server program is its own Go module; the relay's protocol package moves out of its internals so both use it | docs/research/2026-10-31-multi-host.md |
| DL-203 | 2026-10-31 | Constitution amended for Linux: I covers every paired machine; II and III say machine for Mac; IV becomes Good citizen with a Linux part; VIII allows four projects | docs/adr/0001-constitution.md |
| DL-205 | 2026-10-31 | Spec 010's plan and build in one go, without a review stop | ("write and implement the plan. don't stop until it's fully done") |
| DL-209 | 2026-11-01 | Spec 011 (Latchkey plugin for Claude) specified and built without questions, at the maintainer's request | docs/requirements/claude-plugin.md |
| DL-210 | 2026-11-01 | Constitution VIII: the project count (from Spec Kit's template, 2026-10-19) dropped; a new program, service, or package needs a plan naming the requirement it serves | docs/adr/0001-constitution.md |
| DL-216 | 2026-10-29 | Test suites run side by side; the large-log test uses 30,000 entries; every test still runs on every change | .claude/rules/macos.md |
| DL-223 | 2026-10-29 | Specs 003 to 006 reviewed and approved; Files reaches every file the Owner's account can open | maintainer |
| DL-224 | 2026-10-29 | The live checks that need the maintainer (Allow page from claude.ai, removing an app's access, Shell off mid-command, a filled password field, a suspended account) are not run; the tests are trusted | docs/STATUS.md |
| DL-225 | 2026-10-29 | No end-to-end encryption between Claude and the Mac: not possible with custom connectors; not pursued (closes the 2026-10-23 row) | docs/best-practices.md §4 |
| DL-228 | 2026-11-01 | Spec 011 withdrawn: the Latchkey plugin and its catalog deleted (no help getting started, no difference once connected, upkeep on every change); the relay guide back at docs/setup-with-claude.md | ("sure", 2026-11-01), docs/requirements/claude-plugin.md |
| DL-230 | 2026-11-01 | The relay guide tells a new Google free-trial user that the trial ends at 90 days and Google then stops the relay unless they click Activate full account (still free within the limits); it doesn't make them do it | docs/setup-with-claude.md |
| DL-232 | 2026-11-01 | Working functionality first: changes that make a use case work are shipped without asking; reversed decisions are listed at the end of the report | maintainer |
| DL-273 | 2026-11-04 | The screen-state check no longer waits for the display asleep on an unlocked Mac: it lasts only the minutes before the screen lock and never came up in a day of waiting; four states remain (unlocked, locked, lid closed, lid closed and locked) | maintainer |
| DL-275 | 2026-11-04 | No end-of-turn hook: the loose-ends check runs only when a session starts (it kept sending Claude back while the maintainer was stopping it) | ("remove the stop hook"), CLAUDE.md "Nothing left behind" |
| DL-276 | 2026-11-04 | Test items are cleaned up by the check that made them: the screen-state check's sweep runs on exit even when a run fails or is stopped, removes every "Latchkey check" item any run left (files too), and fails the run naming what stayed. No separate cleanup tool, nothing in Latchkey itself | ("you can write to them, as long as you clean up") |
| DL-285 | 2026-11-05 | Live checks after a change run only the use-case groups whose code changed; a full run only for changes all tools share or a new screen state | ("to test every single tool every time?"), CLAUDE.md "Every increment ships" step 7 |
| DL-290 | 2026-11-07 | An end-of-turn hook (scripts/keep-going.sh) keeps Claude working while its per-session work list has open items; pressing Stop, a message saying stop/pause/wait, or any hook failure always ends the turn | ("add it, if you promise stop works") |
| DL-291 | 2026-11-07 | Notes while locked goes through iCloud.com in Latchkey's browser; Shortcuts is dropped for good (running one asked the Owner "Allow … to output 1 note?", and deleting one needs Shortcuts in front) | ("this approach is broken, remove it") |
| DL-293 | 2026-11-07 | The README always says what Latchkey does (per capability) and what works when; a test (ReadmeTests) fails when a capability is not named there. STATUS keeps a short current Next steps above the history. Messenger stays set aside: a Safari-tab route sends reliably only while unlocked | ("is the README always updated as per CLAUDE.md"; "sending messages only when the laptop is unlocked is crazy") |
| DL-296 | 2026-11-09 | Facebook Messenger is left out for good: Meta ended the Mac app on 2025-12-15 and offers no API for personal accounts, so only the web page is left, which is hit or miss (the reason WhatsApp Web went) | ("Nevermind then") |
| DL-311 | 2026-11-16 | Every issue found in Latchkey gets a case in the "regressions" group of the screen-state checks, in the same commit as its fix | ("a rule that any issue we ever find, goes into a regression eval"), CLAUDE.md |
| DL-352 | 2026-11-23 | Every session starts by listing pending feedback reports (files directly in the Mac's Feedback folder) and asks the maintainer whether to look into them in that session, in a separate session, or later; each one looked into is fixed with its regression case where possible, then moved to `Feedback/Handled` | maintainer |
| DL-353 | 2026-11-23 | Claude starts no test sessions of its own against the maintainer's real data: live checks (CLAUDE.md step 7, state-check.sh runs, the `LATCHKEY_CHECK_TO` address) are removed; end-to-end testing and evals are a backlog item to work out properly | ("remove the test session shit. add a backlog item to figure out how to do e2e testing and evals properly") |
| DL-371 | 2026-11-24 | CLAUDE.md's git rules are written for cloud sessions; worktrees are a short note for a local session on the Mac | (chose "Cloud-first git docs"), CLAUDE.md "Git" |
| DL-372 | 2026-11-24 | STATUS's "Last updated" line is only a date (git is the changelog), and a session opens its pull request early, as a draft, so others see what is taken | (chose "Quieter STATUS"), docs/STATUS.md |
| DL-391 | 2026-11-25 | There is no "bot check": a site that works in Safari but not through Latchkey is a bug in Latchkey's implementation until its cause is found and fixed; never dispositioned or reported as the site's protection against bots | ("put it in CLAUDE.md that there's no such thing and it's just a bug in your implementation"), CLAUDE.md "There is no bot check" |
| DL-392 | 2026-11-25 | Whenever something doesn't work through Latchkey, it is Latchkey's bug and gets fixed, never put down to the site, the app, macOS or the user | ("the new rule stays. whenever something doesn't work, it's your problem, it's a bug, and it needs to be fixed"), CLAUDE.md |
| DL-405 | 2026-11-26 | Both ways of working are described in CLAUDE.md itself, not split into a separate local-sessions file | ("All in CLAUDE.md"), CLAUDE.md |
| DL-407 | 2026-11-26 | CLAUDE.md trimmed to about 200 lines with every rule kept: history and dates to decisions.md, finished items out, owner setup to docs/development.md, the maintainer's standing rules in for both kinds of session, a pull request opened at the first commit (the contradicting "only when asked" removed); rule changes proposed one by one | ("Trim and rethink rules"), CLAUDE.md |
| DL-409 | 2026-11-26 | Acceptance rows only for requests about whether Latchkey works somewhere; docs and process work say what changed and what was checked | ("Only 'does it work' asks"), CLAUDE.md "Done means the requester's conditions" |
| DL-411 | 2026-11-26 | Each problem report is asked about once; its id goes to STATUS "Problem reports asked about", later sessions mention it in a line without asking | ("Ask only about new ones"), CLAUDE.md start of session |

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
