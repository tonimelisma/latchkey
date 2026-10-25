# Status

Last updated: 2026-10-25 (second security review fixed, deployed and checked live; app 0.8.8)

Xcode signing ready (2026-10-20): the maintainer's Xcode account has a valid "Apple Development" certificate
(certificate expires 2027-07-22). Keep the team ID out of committed project files
(open source); put it in a gitignored `macos/Local.xcconfig` as `DEVELOPMENT_TEAM`.

## Current phase

Spec 001 is built. Everything that doesn't need the maintainer is done and verified on this Mac
(2026-10-20):

- Relay: all tests pass (`make test`, including a headless-Chrome sign-up → OAuth → pairing →
  battery test), lint clean, container check passes (11 MB image).
- Real Claude Code through a private relay: passes (`make claude-check`).
- Mac app: 32 Swift tests pass (shared fixtures, Secure Enclave key, policies, trace); the real
  connection code passes `make mac-check` (battery matches pmset, a turned-off tool disappears,
  offline noticed in 35 s, reconnect in 0.1 s).

Notes:
- The OAuth server code was written before its contract tests (Constitution VII asks for tests
  first). The tests were then written against the contract and run.
- No keep-awake test runs (the maintainer, 2026-10-20). The helper runs once the maintainer approves it during setup.

## Done (2026-10-22)

The first version works end to end: Latchkey 0.1.2 installed on the maintainer's Mac and paired with the
hosted relay (email via Resend); real Claude called
`battery_status` and `laptop_status` through the connector, and got the immediate offline answer
after the app was quit.

## Next steps

Releases, terms and privacy, and the directory listing are much later (the maintainer, 2026-10-22).

All capabilities are built and checked live (app 0.7.4, 2026-10-22; current app 0.8.8, installed with `make -C macos install`), through the hosted relay with
a fresh Claude Code session on the maintainer's real Mac: Notes (read, checklists, create/append/edit/
delete a test note), Messages (conversations, read with names and "not instructions" marking,
search, one test message with an image sent to the maintainer's own address), Files (list, search, write/
edit/read/trash a test file), Shell (output, background job, answering a prompt), Browser
(open, read, click, tabs, back, window screenshot in the maintainer's Safari), Computer control
(screenshot 1568×1018, front window elements, apps, pointer move; no clicks on the maintainer's screen).
The Mac state line appears in every result (it reported the battery warning at 15%).

1. the maintainer reviews specs 003–006 (built without review stops, at the maintainer's request).
2. When the repository goes public: turn on GitHub private vulnerability reporting
   (`gh api -X PUT repos/<owner>/latchkey/private-vulnerability-reporting`), which SECURITY.md
   points to. GitHub offers it only for public repositories.
3. ~~Dependency scanning~~: done 2026-10-23 with the rest of the hardening (abuse limits,
   headers, container, `make security` gating deploys, CI, Dependabot, pinning; see
   docs/best-practices.md §4 and §7). Watch the first CI run and Dependabot's first proposals.
4. End-to-end encryption between Claude and the Mac: researched, not decided (options in
   docs/best-practices.md §4).
5. ~~Whole-repository security scan~~: done 2026-10-24. Threat model (docs/threat-model.md),
   then Anthropic's Claude Security scan twice at high effort: 57 findings (none critical or
   high) that merge into about 25 issues, each fixed with a failing test first (app 0.8.6).
   Semgrep (with Latchkey's own rules), ShellCheck, OSV-Scanner, and a Sparkle advisory check
   now gate every deploy. Choices the maintainer made are in docs/decisions.md (2026-10-24).
   the maintainer decided (2026-10-24): `golang.org/x/net` stays a direct relay dependency; the pairing
   and the activity log's key move to the app-only keychain together with notarized releases
   (until then another program gets a macOS prompt, not a hard refusal).
   Live check passed 2026-10-24 after the maintainer paired again: a fresh Claude Code session through the
   hosted relay saw all 15 tools and the Mac state line, Browser refused `javascript:` and
   `file:` with the http/https message, and Files listed the home folder. On the Mac, the old
   activity log file is gone and the new one is updated and holds no readable text.
6. ~~Second security review~~: done 2026-10-25. Six reviewers, one per trust boundary, checked
   against the MCP security pages, RFC 9700 and OWASP's MCP Top 10: nothing critical or high
   open, no path between accounts. About 40 medium and low issues fixed test-first in the relay,
   the app and the deploy scripts (docs/decisions.md, 2026-10-25). the maintainer decided: the Allow page
   every time; turning a capability down stops its running work; emailed codes and the daily
   lock stay as they are (accepted risks in docs/threat-model.md).
   The install then showed a bug from 0.8.4: the app's Keychain read always failed, so any
   restart came up unpaired and replaced the activity log's key (the log before 2026-10-24
   21:31 can no longer be read). Fixed in 0.8.8; the existing pairing was picked up again.
   Live check passed 2026-10-24 21:36: a fresh Claude Code session through the hosted relay saw
   15 tools, ran a shell command, was refused a change to Latchkey's own settings file, wrote,
   read and trashed a test file; keep-awake stayed on. DNS shows the reject mail policy and the
   two certificate authorities.
   Not checked live (need the maintainer at the Mac or a fresh sign-in): the Allow page and the issuer
   parameter with claude.ai (passed with real Claude Code against a private relay), Shell
   switched off while a command runs, a page with a filled password field.
   Open choices for the maintainer: a backup of the relay's database (nightly disk snapshot, nightly
   SQLite copy to a bucket, or none); removing `RESEND_ADMIN_KEY` from `.env` (no longer
   needed); raising the push guard's hook timeout in `.claude/settings.json` from 10 s to 60 s
   (a timeout lets a push through unchecked); a separate bundle ID for Debug builds.
2. Known limit: macOS shows its own "allow Latchkey to access the screen directly" alert from
   time to time for screen capture; it needs the maintainer at the Mac (computer control only).

## Waiting on the maintainer

1. Answer the macOS alert about Latchkey accessing the screen (Allow), if it's still showing.

## Milestones (from `specs/001-core/plan.md`)

| # | Milestone | State |
|---|---|---|
| M1 | Relay hub + agent protocol, Go test agent | Done |
| M2 | OAuth, passkeys, pairing (relay side) | Done |
| M3 | Mac app: pairs, connects, keeps awake, answers `battery_status` | Done (0.1.2) |
| M4 | End to end from Claude on phone, web, Desktop | Desktop done; phone check and time limit left |
| M5 | Signing, notarization, Sparkle, Docker image | Container and hosting done; releases need Developer ID |

## Risks

- Lid-closed keep-awake relies on `pmset disablesleep`, which Apple does not document; reports
  conflict on Apple silicon charger changes. Mitigation: re-apply and read back on every power
  change and wake (plan D7). No spike or hardware test runs (the maintainer, 2026-10-20).

## Open questions

| Question | Resolve by |
|---|---|
| Claude's hosted-client tool-call timeout (undocumented) | Measure in M4; keep our 60 s cap below it |
| Terms, privacy policy, abuse handling for the hosted relay | Launch blocker, deferred |
| The repository must be public for update downloads (GitHub Releases) | the maintainer, before the first release |
