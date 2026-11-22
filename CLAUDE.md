# Latchkey

Your Mac, at Claude's fingertips from anywhere. A native Swift menu bar app keeps an outbound
WebSocket to an always-on Go relay; the relay is the MCP server Claude connects to as a custom
connector. Claude on web, Desktop, iOS and Android can then use the Mac behind a home router, and
gets an immediate, clear answer when the Mac is offline. Free, open source, self-hostable.
Apple silicon, current + previous macOS. Owner: Toni Melisma (`tonimelisma`).

**At the start of every session, read `docs/STATUS.md`** (current phase, next step, open
questions). Then read the spec folder you are working in.

## "Do the next step"

When the maintainer says "next step", "continue", or similar: take the first item under "Next steps" in
`docs/STATUS.md`, do it following the process below, verify it, then update `docs/STATUS.md`
(mark it done, write the new next steps) and commit. Stop and report in plain language when the
step is done or needs a decision from the maintainer.

## Source of truth

- `memory/constitution.md`: nine principles every plan must pass. Change only with the maintainer's approval.
- `specs/NNN-name/`: `spec.md` (what/why), `plan.md` (how), `research.md`, `data-model.md`,
  `contracts/`, `tasks.md`. Specs win over every other doc.
- `docs/decisions.md`: index of approved decisions, linking to spec IDs. Don't re-ask these.
- Topic rules load automatically from `.claude/rules/` when you touch matching files.

## Development process (spec-driven)

1. Specify what and why in `spec.md`. No technology. Requirements in EARS form ("When X, the
   system shall Y") with stable IDs: never renumber; mark removed ones "withdrawn".
2. Mark anything undecided `[NEEDS CLARIFICATION: ...]`. Never guess.
3. Plan the how in `plan.md`; every decision names the requirements it serves; end with the
   constitution check.
3a. Before a plan, contract, or task list is done, check that it holds together: every
   requirement has a mechanism in the plan and, where it crosses the relay–Mac boundary, a
   message in the contracts; no two docs contradict each other; milestone order matches the
   dependencies. Fix gaps that follow from the spec; ask the maintainer only where the spec leaves a real
   choice. Never hand the maintainer a plan with known gaps.
4. Break into `tasks.md`; each task testable, parallel-safe ones marked `[P]`.
5. Implement test-first: contract and integration tests written and seen failing first.
   Integration tests use a real MCP client, not mocks.
6. New capabilities get their own `specs/NNN-name/` on branch `NNN-name`, one at a time, in this
   order: files, Notes + iMessage, shell, browser and computer control. Start each with research
   (existing MCP servers, macOS APIs, permissions, risks) and an interview of the maintainer; stop for
   the maintainer's review before writing tasks or code.

IMPORTANT: specs, `docs/STATUS.md`, `docs/decisions.md`, and `README.md` are updated in the same
commit as the code or decision that changes them. Never let them drift (README added by the maintainer,
2026-10-23). The README always says, in plain words, what Latchkey does (each capability: what
Claude can and can't do with it) and what works when (while locked, only while unlocked, the
never-disturb rule and its exceptions); any change to a capability's tools or screen-state
behavior updates those sections (the maintainer, 2026-11-07). `ReadmeTests` fails when a capability isn't
named there.

## Working with the maintainer

- Plain, short language. Lead with the answer. Explain unavoidable jargon in a few words.
- Never use internal labels with the maintainer (milestone codes like M1, task IDs like T015, requirement
  IDs, command names like `make run`) without saying in words what they are. Questions especially
  must make sense to someone who hasn't read the plan.
- No manual work for the maintainer. Claude runs every test and check itself, scripted. Ask the maintainer only for
  what only the owner can do (his accounts, his devices, approvals), keep it to the minimum, and say so
  plainly up front.
- the maintainer wants complete solutions, not partial matches. Say plainly when something falls short.
- When work is blocked on something only the owner can do, build everything around it, prepare the
  blocked step so it is a single action for him, and list all such steps together at the end.

the maintainer's standing rules for all his projects (copied from his personal instructions, which don't
reach cloud sessions):

- When it is already clear what the maintainer wants, do it. Never ask whether to do it, how to do it, or
  which piece to do first, and never end a turn with a go-ahead question or "Yes, do it" button
  (the maintainer, 2026-11-05: "never ask me about whether or how to implement when it's already clear what
  I want!"). Ask only for what only the owner can do (his accounts, devices, approvals) or a real
  product choice he hasn't made yet.
- Never end a turn while any item the maintainer asked for can still move forward without him. When one
  item is blocked (the Mac locked, something only he can do), go on to the next unblocked one;
  stop only when every item is done or truly blocked, and list just the the maintainer-only steps at the
  end (the maintainer, 2026-11-07: "You promised not to stop before everything is done!! Several times").
- Live tests may write to the maintainer's real apps; every test removes what it made in its own teardown,
  even when it fails, and confirms the removal. Never leave test data behind.

## the maintainer decides

IMPORTANT: the maintainer makes every product and engineering choice. Claude proposes; the maintainer picks.

- Wording and visual design users see (pages, emails, menus, icons): Claude drafts it, reviews it
  against Apple's Human Interface Guidelines and common usability guidance, and never asks the maintainer
  to confirm it.
- Ask the maintainer about: features and behavior users see, libraries and tools, architecture,
  repository layout, protocol or schema shape, milestone and task order, test approach, temporary
  workarounds, user-facing defaults. Never make one of these silently.
- Don't ask about low-level implementation details (encodings, internal function names, private
  helpers, file names inside a package). Decide them yourself: weigh two or three options, pick
  one, and record options, pros and cons, and the choice in `research.md` or the contract.
- Ask with the AskUserQuestion tool: multiple choice, recommended option first with a one-line
  why. Batch related questions (up to 4 per call).
- Anything not already settled in a spec, plan, or `docs/decisions.md` is undecided. Ask before
  acting on it, and never write it into a doc as if it were settled.
- When a task needs choices, ask them all before starting the work, not after.
- Don't re-ask what `docs/decisions.md` already records.
- Record each answer in the spec or plan and in `docs/decisions.md`, in the same commit.

## Git and worktrees

IMPORTANT: every session or task that changes files works in its own git worktree (the maintainer,
2026-10-23), so agents never overlap in one checkout (a cloud session's VM is its own checkout:
see "Cloud sessions"):

- Before the first change, call `EnterWorktree` with a short task name (it branches from the
  latest `origin/main` under `.claude/worktrees/`). Never edit, build, or commit in the main
  checkout at `~/Development/latchkey`; it stays on `main`, untouched.
- In a fresh worktree, `scripts/link-local-files.sh` links the gitignored personal files from the
  main checkout (`.env`, `CLAUDE.local.md`, `macos/Config/Local.xcconfig`). The Mac Makefile,
  `package.sh`, and `deploy/deploy.sh` run it themselves; `package.sh` refuses to build without the
  signing team, because a differently signed app loses the installed app's permissions and pairing.
- Merge by fast-forward: `git fetch origin && git rebase origin/main`, then `git push origin
  HEAD:<branch>` and `git push origin HEAD:main`. If main moved meanwhile (another session),
  rebase again and retest. Never force-push (one exception, approved by the maintainer 2026-10-23:
  rewriting history to remove the relay's address).
- A worktree is removed the moment its work is on main (the maintainer, 2026-10-24): no stale copies on
  disk or branches in git. A session leaves with `ExitWorktree` (`remove`) as soon as its task is
  merged; whoever merges a helper agent's branch removes that agent's worktree right away
  (`git worktree unlock <path>`, `git worktree remove <path>`, `git branch -d <branch>`: Claude
  Code keeps it locked while the session runs, and never resumes a helper after its branch is on
  main; start a new one). Leaving with `keep` and waiting for a script is not the way (it left a
  helper's copy behind on 2026-10-25). Two checks enforce it: `scripts/tidy.sh` (after every push
  and at every session start) removes any worktree that is merged, clean, and not held by a live
  session, and a helper's worktree even while its session runs once its commits are on main and
  no program is running in it; `scripts/loose-ends.sh` names any finished helper worktree still
  on disk before a turn can end. Only a copy with no commits of its own waits an hour, since a
  helper agent may still be starting in it. `ExitWorktree` (`remove`) refuses whenever the session
  made commits, even when they are already on GitHub's main (it counts from where the branch
  started). So before leaving: check that nothing is uncommitted and that `git merge-base
  --is-ancestor HEAD refs/remotes/origin/main` succeeds, then call it with `discard_changes: true`.
  That check is the only thing that makes the override safe; without it, never use it.
- Stage files by name, never `git add -A` or `git add .` (unfinished work of others was committed
  that way on 2026-10-23). Never stash (the stash is shared between worktrees; see below).
- Public remote `github.com/tonimelisma/latchkey` (public since 2026-10-31), default branch `main`. Small commits. Open
  PRs only when asked.

## Every increment ships (the maintainer, 2026-10-23)

IMPORTANT: every working increment, however small, is published and installed. In order:

1. Tests and lint pass for what changed (`make test` / `make lint` in `relay/` and `macos/`).
2. Never write a version number by hand: a release is a tag on a commit on main (`mac-<x.y.z>` for the
   Mac app, `linux-<x.y.z>` for Linux; Linux was `server-v<x.y.z>` until 0.1.4), given at install or release time by
   `scripts/release-tag.sh` (the highest tag + 1; GitHub refuses a taken one, so sessions never
   share a number; the maintainer, 2026-11-04). A commit already tagged keeps its number.
3. Update specs, `docs/STATUS.md`, `docs/decisions.md`, and `README.md` in the same commit.
4. Commit (files by name) and fast-forward `main` (above).
5. If `relay/` changed: `deploy/deploy.sh`. If `linux/` changed:
   `make -C linux release` (installed servers update themselves within a day).
6. If `macos/` changed: `make -C macos install` builds the disk image, quits the running app
   cleanly, replaces `/Applications/Latchkey.app`, starts it, and checks it reports the new
   version (pairing and permissions carry over). the maintainer never installs by hand. Installs and
   deploys run one at a time (a lock; the next waits), and an install refuses a checkout that
   isn't exactly origin/main, so merge and push first, then install (2026-11-04). The install
   tags the commit, then builds the image for that number.
7. If behavior changed: a live check through the hosted relay with a fresh Claude Code session
   (`claude -p "<prompt>" --allowedTools=mcp__claude_ai_Latchkey`: with a space instead of `=`,
   the option takes the prompt as a second tool name); this session's own connector keeps the
   tool list it started with. Check only what changed: run `state-check.sh run <dir> <group…>`
   with the groups whose code changed, never every group by habit (the maintainer, 2026-11-05: a full run
   sends about six emails). A full run is for changes every tool shares (the connection, the
   relay's tool handling) and for refreshing `docs/use-cases.md` in a new screen state.

## Nothing left behind (the maintainer, 2026-10-23 and 2026-10-24)

IMPORTANT: the maintainer never hears about loose branches, stashes, or leftovers, and never asks for a
cleanup. No work is ever lost. At the end of every turn:

- Finished work is merged into `main` and pushed to GitHub.
- Unfinished work is committed and pushed to its own branch (WIP commits are fine), and the reply
  says in a line what is still open. Nothing lives only on this Mac.
- Leftovers found from earlier sessions (unmerged branches, stashes, abandoned worktrees, Dependabot
  updates) are integrated: tested and merged into main if they work, otherwise reported to the maintainer
  with what they contain. Delete a branch or stash only after its work is on main.
- No stashes at all: set work aside with a commit on your branch.

Enforced by hooks in `.claude/settings.json` (`scripts/hooks.sh`):
- `scripts/loose-ends.sh` lists anything not safely on main: this worktree's uncommitted,
  unpushed, or unmerged work; stashes; branches (local or GitHub) not on main and not checked out
  anywhere; unpushed branches; worktrees with uncommitted work untouched for a day; the main
  checkout off `main` or dirty. It runs when a session starts (Claude is told). It no longer runs
  when a turn ends: it sent Claude back again and again while the maintainer was stopping it (the maintainer removed
  that hook, 2026-11-04).
- `scripts/keep-going.sh` runs when a turn ends (the maintainer, 2026-11-07: "add it, if you promise stop
  works"): while `~/.claude/worklists/<session id>.md` has open `- [ ]` items, it sends Claude
  back to the next one. Keep that list for every multi-item request: `- [x]` when done and
  verified, `- [owner] …` for what only the owner can do. Stop always works: the Stop button skips
  the hook, a latest message saying stop/pause/wait lets the turn end, any failure lets it end,
  and Claude Code ends it after 8 send-backs in a row.
- Commands that can lose work are refused: `git stash` in any spelling (only `list` and `show`
  are allowed), force-push (`-f`, `--force…`, or a `+refspec`), `git reset --hard`,
  `git clean -f`, `git branch -D`, `git checkout -- .`. A `git push` is also refused while
  `scripts/private-values-check.sh` finds one of the deployment's private values in a tracked
  file or any commit. Without `jq`, every command that mentions git is refused. Delete merged branches
  with `git branch -d`; never remove a worktree with `discard_changes` unless its commits are on
  main.
- After every push and at every session start, `scripts/tidy.sh` runs automatically (Claude Code
  hook in `.claude/settings.json`): branches merged into main (local and GitHub; never main, the
  current branch, or a branch checked out in a worktree), finished worktrees (as soon as merged),
  stale refs, every disk image except the newest release's (highest `mac-` tag), built apps
  under `macos/build/DerivedData/Build/Products` (in the main checkout and in removed worktrees),
  and all but the newest relay Docker image. Last, it fast-forwards the main checkout when it is
  on `main`, clean, and only behind. Run it by hand after a push made outside Claude Code.
- Delete temporary files (scratch scripts, copies of databases, old app copies, servers' `/tmp`
  files) as soon as the task that needed them is done; scratchpad folders end empty.
- Never commit the hosted relay's address, its server details, or the Apple team ID; they live in
  the gitignored `.env`, `macos/Config/Local.xcconfig`, and `CLAUDE.local.md` (the maintainer, 2026-10-23).

## Every issue becomes a regression case (the maintainer, 2026-11-16)

Claude's own reports of what didn't work arrive as files in
`~/Library/Application Support/Latchkey/Feedback` (spec 001 FR-690 to FR-695); read new ones at
the start of a session about Latchkey's behavior, and treat each as an issue found.

IMPORTANT: every issue found in Latchkey (by the maintainer, an agent's feedback report, a live check, or
a test) gets a case in a regressions group of `macos/scripts/state-check/cases.json`
("regressions", or "regressions-browser", "-shell", "-computer", "-other" by area), in the same
commit as its fix: the id names it, `case` says what went wrong and when, `steps` say
how a fresh agent checks it and what counts as working. Cases never write anything they don't
remove. Run `state-check.sh run <dir> <its group>` after every fix that touches a case's area.

## Never disturb the user (the maintainer, 2026-11-07; Constitution IV)

IMPORTANT: while the Mac is unlocked, someone may be using any app. Latchkey never brings a
window to the front, never drives an app's window they may be using (selection, view, text),
and never moves the pointer or types into their apps. Background work that can't touch what they
see is fine (scripting or databases without a window; Latchkey's own off-screen browser). A feature that would need the front or another app's window is not built, not even
with a guard. Exceptions the maintainer chose: computer control, acting in the user's own Safari tabs, the
shell's `open`. Unreliable routes (WhatsApp Web) are left out. Removed for this on 2026-11-07:
Mail, WhatsApp sending, Notes' window editing, Messages' window actions, Reminders' window setters.

## Cloud sessions (claude.ai/code; 2026-11-21)

A cloud session (`CLAUDE_CODE_REMOTE=true`) is a fresh Ubuntu 24.04 VM, run as root, with one
clone of this repository: no Swift, Xcode, or macOS, and no `.env`, `CLAUDE.local.md`, or
`Local.xcconfig`. Started from claude.ai/code or the phone it has the maintainer's connectors, Latchkey
included, so it reaches the Mac; started with `claude --cloud` it has none. Everything above
applies, except:

- No worktree: the VM's clone is the session's own. Skip `EnterWorktree`, `ExitWorktree` and
  `link-local-files.sh`; commit on the session's branch and fast-forward `main` as usual.
  GitHub's proxy refuses branch deletions and tag pushes, so the merged branch stays on GitHub
  until the Mac's `tidy.sh` deletes it, and nothing that tags (`scripts/release-tag.sh`, an
  install, a Linux release) can run here.
- Hooks (`scripts/hooks.sh`): session start runs `scripts/cloud-setup.sh` first (jq, lsof, the
  pinned ShellCheck, uv; Go modules, the pinned Go tools and Semgrep, and test builds warm in the
  background, logged to `~/.cache/latchkey-cloud-setup.log`, done when `…log.done` exists), skips
  `tidy.sh`, and still reports loose ends. The guard is unchanged. No `tidy.sh` after a push. The
  work list for `keep-going.sh` is `~/.claude/worklists/<session id>.md` in the VM.
- Pushes need the private values: the cloud environment's variables `LATCHKEY_PRIVATE_DEPLOY_HOST`,
  `LATCHKEY_PRIVATE_DEPLOY_DNS_ZONE`, `LATCHKEY_PRIVATE_DEPLOY_VM`, `LATCHKEY_PRIVATE_DEPLOY_PROJECT`,
  `LATCHKEY_PRIVATE_DEVELOPMENT_TEAM`, `LATCHKEY_PRIVATE_LATCHKEY_DEFAULT_RELAY_HOST` (the maintainer sets
  them once; they aren't secrets, only kept out of the repository). Without any of them
  `private-values-check.sh` can't check, and the guard refuses every push. Never put a secret
  (`.env`'s keys and tokens) in the environment: everyone using it can read it.
- Relay and Linux program: `make test`, `make lint` and `make script-tests` in `relay/` and
  `linux/` run here. `make security` also fetches from `semgrep.dev`, `vuln.go.dev` and
  `api.osv.dev`, which the default "Limited" network blocks; they work once those are in the
  environment's allowed domains. Docker is there for `make test-linux` and `make check`. Start a
  full `make test` once the warm-up is done (its `.done` file): the relay's timing tests are
  sensitive to a busy 4-CPU VM. On Linux, `make lint` also checks the Linux-only files the Mac
  never sees (`*_linux.go`).
- Deploys and releases stay on the Mac, in a local session: `deploy/deploy.sh` and
  `make -C linux release` need `.env`'s secrets, the Mac's gcloud and GitHub sign-ins, and a tag
  push. They don't go through Latchkey's `shell_run` either: a production deploy can't be tried
  first, and it writes outside the command's fence (gcloud's settings, Docker, the deploy lock).
  A cloud session merges to `main` and lists "deploy the relay" or "release the Linux program"
  as a step for a local session at the end.
- Mac app: build and test on the Mac through Latchkey's `shell_run` (the maintainer's Mac in
  `machines`), from the pushed branch in the command's scratch folder (deleted or moved to the
  Trash when it ends), with `uses: ["open"]` (the tests run in an app; spec 004 FR-335):
  `set -o pipefail; cd "$LATCHKEY_SCRATCH" && git clone -q --depth 1 --branch <branch>
  https://github.com/tonimelisma/latchkey.git lk && cd lk/macos && xcodegen generate --quiet &&
  xcodebuild -project Latchkey.xcodeproj -scheme Latchkey -destination 'platform=macOS'
  -derivedDataPath "$LATCHKEY_SCRATCH/dd" test -quiet 2>&1 | tail -40; rm -rf "$LATCHKEY_SCRATCH/lk"
  "$LATCHKEY_SCRATCH/dd"` (the clone and build go, so nothing fills the Trash), then `shell_check` the
  job until it ends (`build` instead of `test` to only build). A pass prints `** TEST BUILD
  SUCCEEDED **` (the build, fenced) and `** TEST EXECUTE SUCCEEDED **` (the tests, outside the
  fence), not `** TEST SUCCEEDED **`; a scratch folder over 100 MB is deleted at the end, so keep
  a log you need in Downloads and delete it after. Lint the same way with
  `swift format lint --strict -r App Shared Helper Tests` in `macos/`. This tests the app
  signed ad hoc (no `Local.xcconfig` there); `make -C macos test` in a local session is the
  signed run.
  Never run `make -C macos install` through Latchkey: it quits Latchkey, which stops the command
  mid-install (spec 004 FR-309). The install stays a step for a local session, listed at the end.
- Screenshots of the Mac app: `computer_look`, only while the Mac is unlocked, and never acting
  in the user's windows (above).
- Live checks (`claude -p` and `state-check.sh`) come after the install or deploy, so they run
  in the same local session. A cloud session can try Latchkey's tools through its own connector
  (with the tool list it started with) to look at behavior, but that is not the live check.

## Gotchas

- `~/Development/Relay` is an unrelated project. This repo is `~/Development/latchkey`.
- The relay must never wait on the Mac without a deadline (Constitution II).
- A capability the user turned off must not appear to Claude at all (Constitution III).
- A relay test or local check that registers its own client must set
  `AllowedClients: oauth.AnyClientHost()`; the default accepts only clients on claude.ai, and
  `/register` answers 403.
- Never start a relay version from before the key file (2026-10-25) on a database a newer one
  has opened: it can't read the encrypted keys. `deploy.sh` handles this for the first deploy only.
- Changing the text of `relay/internal/account/templates/terms.html` or `privacy.html` means
  changing `LegalEffectiveDate` in `relay/internal/account/legal.go`. A new table needs a row in
  `data-model.md` and a phrase in the privacy policy (a test fails otherwise).

## Commands

Relay (run in `relay/`):
- `make test`: all tests, with the race detector (includes a headless-Chrome test; skipped if
  Chrome is missing)
- `make test-short`: the same without the browser test
- `make claude-check`: real Claude Code against a private relay and the pretend Mac
- `make lint`: golangci-lint (pinned in the Makefile) with gofumpt; must report 0 issues
- `make fmt`: format
- `make run`: run locally with development defaults (data in `relay/.data/`)
- `make security`: every security check (known vulnerabilities, committed secrets and private
  values, Semgrep, ShellCheck, tidy modules); the deploy runs it first
- `make script-tests`: tests of the deploy and repository scripts (no server, no network)

- `make mac-check`: the Mac app's real connection code against a private relay (battery vs
  pmset, tool off, silent network cut, reconnect)

Hosted relay: `deploy/deploy.sh` deploys to the host and Google Cloud VM named in the gitignored
`.env` (see the script's header), behind that VM's Caddy; needs `CLOUDFLARE_API_TOKEN` and `RESEND_API_KEY`
(send-only) in the gitignored `.env`, plus `RESEND_ADMIN_KEY` (full access) for the first run that
sets up the sending domain (removed from `.env` 2026-10-25, once the domain was verified).
It deploys only a clean checkout at origin/main, and goes back to the previous version if the new
relay doesn't answer. `.env` may also hold `OPERATOR_NAME`, `OPERATOR_CONTACT`, `OPERATOR_LAW`,
`OPERATOR_PROVIDERS`, and `BACKUP_DAYS` (free text in single quotes): they switch on the relay's
terms and privacy pages. `deploy/backup-schedule.sh` turns on the nightly copy of the server's
disk (kept 14 days).
Operator commands run inside the relay's container: `docker exec latchkey-relay /relay account
list | account suspend <email> [reason] | account unsuspend <email> | account delete <email> |
block <email> [reason] | unblock <email> | block list`; `relay reset-keys --confirm` (relay
stopped) deletes the stored keys when the key file is lost. Any other argument prints the list
and exits 2; no arguments starts the server.

Mac app (run in `macos/`; `project.yml` is the source, the `.xcodeproj` is generated):
- `make test`: unit and contract tests (Swift Testing); exit code is the result
- `make lint` / `make fmt`: swift-format
- `make build` / `make run`: build, or build and open the app
- `make dmg`: the installable disk image, `build/Latchkey-<version>.dmg`, for a commit that
  already has its release tag (`make install` gives one)
- `make install`: the disk image, installed into /Applications and started (every increment)
- Signing: copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and set your team ID

Linux server program (run in `linux/`, its own Go module; spec 010):
- `make test` / `make lint`: tests that run anywhere (Linux-only ones skip), golangci-lint
- `make test-linux`: every test on Debian with systemd in Docker (Docker must run)
- `make check`: end to end: private relay, pretend Mac, the program installed by install.sh in a
  Debian container, a real MCP client (`-claude` in `relay/cmd/linuxcheck` adds Claude Code)
- `make release`: build, sign (`SERVER_SIGNING_KEY` in `.env`), tag the commit (must be origin/main)
  `linux-<next number>` and publish it there (every increment ships)

Screen states (`macos/scripts/state-check/`): `state-check.sh run|wait|report <folder outside the
repo>` tries every use case in `cases.json` through the hosted relay with real Claude Code, in
the screen state the Mac is in (unlocked, locked, lid closed; the maintainer dropped display asleep but unlocked, 2026-11-04); `report` writes
`docs/use-cases.md`. Each run also logs what took focus, raised a window, moved the pointer, or
used the clipboard (`<state>/focus.log`; `LATCHKEY_CHECK_PARALLEL=1` runs one group at a time so
each line belongs to one group). Needs `LATCHKEY_CHECK_TO` (the maintainer's own address, from `CLAUDE.local.md`).
Claude Code here runs on the maintainer's Claude subscription; the dollar cost it prints is only what the
same use would cost paid per use.

<!-- Maintainers: keep this file under ~100 lines. Status and decisions live in docs/, topic
knowledge in .claude/rules/, multi-step procedures in docs/. Test each line: would removing it
cause Claude to make mistakes? -->
