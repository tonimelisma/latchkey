# Cloud sessions (claude.ai/code)

A cloud session can write, test and push everything, but it has no macOS and can't release. So the Mac
app's checks, the merge and the release happen in a local session on a Mac (CLAUDE.md, "Two ways to
work"): `script/ci` there runs what the pull request's commit still needs, then `script/stage pre-merge`
and `post-merge`. GitHub runs nothing
([ADR 0256](adr/0256-checks-and-releases-run-on-the-developers-mac.md)).

Everything in CLAUDE.md applies. A cloud session (`CLAUDE_CODE_REMOTE=true`) is a fresh Ubuntu
24.04 VM, run as root, with one clone of this repository: no Swift, Xcode, or macOS, and none of
the gitignored local files (`.env`, `Local.xcconfig`). Started from claude.ai/code or the phone it
has the user's connectors, Latchkey included (used to reach a Mac only for a live check the
person running the session asks for); started with `claude --cloud` it has none. In addition:

- No worktree: the VM's clone is the session's own. Skip `EnterWorktree`, `ExitWorktree` and
  `link-local-files.sh`. Git as in CLAUDE.md, "Git, CI and PRs": one branch and one pull request
  per increment, pushed early (the VM is reclaimed), never replaced; main merged in, never
  rebased onto. The push hook (`script/setup-hooks`) asks for `script/ci` first, and lets a
  commit pass whose only missing part is the Mac app's. Pull requests go through the REST API
  (`gh api repos/tonimelisma/latchkey/pulls -f head=<branch> -f base=main -f title=… -f body=…`)
  or the GitHub MCP tools (`create_pull_request`, `update_pull_request_branch` to merge main in on GitHub); GraphQL through the session's proxy
  doesn't work, so `gh pr …` fails. The proxy refuses tag pushes, release writes and branch
  deletions: releases are made on the Mac, and branches are deleted by GitHub (merged) or by the
  Mac's next `script/stage post-merge` (closed), never by a session or through Latchkey on the Mac.
- The session-start hook runs `scripts/cloud-setup.sh` (jq, lsof, the pinned ShellCheck, uv; Go
  modules, the pinned Go tools and Semgrep, and test builds warm in the background, logged to
  `~/.cache/latchkey-cloud-setup.log`, done when `…log.done` exists). Never put a secret (a key
  or token) in the environment: everyone using it can read it (its one variable, below, is the
  exception).
- The environment holds one client secret, `MELISMA_SECRETS_CLIENT_SECRET`, which can read the
  secrets a session needs. Beside it, not secret: `AZURE_TENANT_ID` (the tenant), `AZURE_CLIENT_ID`
  (the app that signs in), `LATCHKEY_KEYVAULT_DEV` and `LATCHKEY_KEYVAULT_RELEASE` (the two vaults'
  names); their values live in the private repository that manages them, never here. Every other
  secret a tool needs it reads from the vault itself when it runs (nothing written to disk):
  `relay/internal/keyvault` signs in as that app when the secret is set, has no built-in tenant, app
  or vault, and says in its error which variable is missing, or which secret it couldn't read and
  why, never a value. No network secrets and no `request_credential`. Network: "Limited" plus
  `login.microsoftonline.com`, the two vaults' hosts, the problem-report intake, and `semgrep.dev`,
  `vuln.go.dev` and `api.osv.dev` (`make security`, below).
- Relay and Linux program: `make test`, `make lint` and `make script-tests` in `relay/` and
  `linux/` run here. `make security` also fetches from `semgrep.dev`, `vuln.go.dev` and
  `api.osv.dev`, which the default "Limited" network blocks; they work once those are in the
  environment's allowed domains. Docker is there for `make test-linux` and `make check`. A
  session runs only the tests it wrote or touched, with `go test -run` (CLAUDE.md, "Increment
  lifecycle" 4), and `script/ci` once at the end. Run it as `setpriv --bounding-set=-dac_override script/ci`: the session is
  root, which writes to read-only folders too, and a test that a save fails there needs an ordinary user's limits. Start them once the warm-up is done (its `.done`
  file): the relay's timing tests are sensitive to a busy 4-CPU VM. On Linux, `make lint` also checks the Linux-only files the Mac
  never sees (`*_linux.go`).
- The hosted relay's server (it also runs the feedback intake): CLAUDE.md, "Production". A
  session investigates it itself through the private repository that documents it, never
  through Latchkey's shell, and copies no fact about it into this repository
  ([ADR 0245](adr/0245-production-is-investigated-read-only-through-a-private-repository.md)).
- Mac app without the Mac: a session can change its code but not build or test it. It says so in the pull
  request, and a local session runs `script/ci`.
- Problem reports (spec 014): `go run ./cmd/latchkey-reports list` in `relay/` lists the open
  reports at the intake (`latchkey-feedback.melisma.net`) and opens them;
  `latchkey-reports show <id>` writes one report as files (each call, its pictures, each page's
  source and record, the logs) into a new folder under `$TMPDIR`, never the repository, for
  reading with the file tools; `latchkey-reports delete <id>` deletes a dispositioned one. It needs the developer's private
  key in `LATCHKEY_REPORTS_KEY` and the intake's token in `LATCHKEY_INTAKE_TOKEN`; when they aren't
  set (the usual case) it reads both from Key Vault itself (`latchkey-reports-private-key`,
  base64 as `latchkey-reports keygen` writes it, and `latchkey-intake-developer-token`; the
  environment, above). Report contents stay
  in the session's output.
- End to end (spec 015): `make -C relay e2e` runs the checks the changed files select
  (`relay/e2e/capabilities.json`) with a real MCP client through a private relay; they are reported, not
  required. Tool descriptions aren't compared
  with saved copies (the snapshots were removed, decided 2026-11-26). Docker Hub refuses this VM's pulls (rate limit), so the
  parts that need Docker run on the Mac.
- No Mac (CLAUDE.md, "Two ways to work"): a cloud session never uses
  Latchkey to reach the developer's own Mac while developing: no builds, tests or lint through
  `shell_run`, no requests to the Mac's updater, no `computer_look` screenshots. What needs
  a Mac waits for a local session (spec 016). The one exception is a live check the maintainer asks
  for in this session; it never quits or installs Latchkey (spec 004 FR-309).
- No live checks: Claude starts no test sessions against anyone's real data, except one the
  person running the session asks for. The test strategy is spec 016 (`docs/requirements/test-strategy.md`).
