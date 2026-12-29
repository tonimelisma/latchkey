# Lessons

Bounded: rules learned the hard way that are not obvious from the code, and problems still open.
When an open problem is solved, or a rule moves into a test, an ADR or CLAUDE.md, its entry is
deleted here. Path-specific rules learned on the Mac app and the relay live in `.claude/rules/`.

## Rules learned

- A scripted edit must assert that the old text is there: after a formatter rewrapped a line, a
  silent replace shipped two releases without Browser and Computer control registered (guarded
  now by `everyCapabilityIsRegistered`; `.claude/rules/macos.md`).
- Never pause, disconnect or turn down capabilities on an installed app for a check: its user's
  own Claude sessions use it. Test those in unit tests or `e2e mac`.
- A tool that guesses what a page or app state means fails in ways no test foresaw: a sign-in
  tool that judged page states caused most of a weekend's failures, which is why a tool reports
  and the AI judges (ADR 0001, X).
- Anything decided at an app's start must not read state that only arrives a moment later: the
  setup window opened on every start while "is this Mac paired?" was read from a connection
  that hadn't reported yet.
- A busy Mac's timing differs from an idle one's (a 2.8 s limit measured 13.6 s beside other
  test programs): tests that measure time limits run alone (`macos/scripts/shard-suites.py`).
- When a size limit grows, measure every per-item cost at the new largest size: the report's
  proof of work cost a second at 64 KB and hours at 5 MB, which kept the hosted relay's core busy
  while it looked idle (2026-11-29, `TestProvingALargeReportHashesItOnce`).
- An app's answer to an Accessibility action doesn't say whether the action happened: Finder
  opens a sidebar folder on `AXOpen` and answers -25205 (2026-11-29, ADR 0202). Judge an action
  by what the window shows afterwards, against a run without it.

- Go's regexp has no DFA: a case-insensitive pattern with alternatives and no literal prefix
  runs at about 1 MB/s or less, so over megabytes of text it costs tens of seconds (the report's
  key=value secret pattern, 50 s of a 58 s `feedback`, 2026-11-29). Find where a match can start
  with `strings.Index` first, and run the pattern anchored there (`internal/mcpserver/blank.go`).
- A control in another site's frame inside closed shadow roots is invisible to the page's own
  scripts, so the list showed nothing to click (2026-11-29, ADR 0211). Before blaming a site,
  measure the view's signals against Safari's and list what a person would see.

- When another app stops answering Latchkey, read macOS's own log of that Mac first
  (`/usr/bin/log show`; zsh's `log` is a builtin): an app's main thread that stopped shows as a
  silence on its main thread while its other threads go on. Safari's "Automation check didn't
  answer" of 2026-11-29 was the lid closing with no display on, which no Latchkey log said
  (research 2026-11-29). Default-level lines are gone within hours, so read it the same day.

## Open problems

- 312 requirements have no tagged test yet.
- Some items from the spec task lists are open, mostly live checks.
- Open items: acceptance rows not yet verified live, the hosted relay's open questions.
- Lid-closed keep-awake relies on `pmset disablesleep`, which Apple does not document; reports
  conflict on Apple silicon charger changes. Mitigation: re-apply and read back on every power
  change and wake ([ADR 0008](adr/0008-keep-awake-smappservice-helper-daemon.md)); no hardware
  test runs it (decided 2026-10-20).
- On a Linux server, a click on a link whose new tab turned into a file once took the call's whole 26 seconds,
  although the file was saved (`TestAPagesFilesAreSaved`, 2026-12-29). It didn't come back in about 420 more clicks,
  and closing a tab while it is attached to doesn't cause it. The program's log now says which step of the answer took
  the time ("a page's answer ran out of time").
