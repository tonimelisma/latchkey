# 0198. Decision log: the hosted relay, its server, and secrets

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-10-23 to 2026-11-28 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
the hosted relay, its server, and secrets. Each row keeps its alias `DL-NNN`, its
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
| DL-087 | 2026-10-23 | SECURITY.md with GitHub private vulnerability reporting (switched on when the repository is public) | SECURITY.md |
| DL-089 | 2026-10-23 | After every push, merged branches (local and remote), stale worktrees, old disk images, and old relay images are removed automatically (scripts/tidy.sh via a Claude Code hook) | CLAUDE.md Git |
| DL-092 | 2026-10-23 | Manual approvals on the Mac are not a security measure for Latchkey; not pursued | docs/best-practices.md §4 |
| DL-093 | 2026-10-23 | No sensitive-site rule for the browser (a product change, not security) | docs/best-practices.md §2 |
| DL-095 | 2026-10-23 | Belt-and-suspenders hardening with no change to normal use: relay abuse limits, body and header caps, security headers, unused-client cleanup, hardened container; `make security` (govulncheck, gitleaks, tidy) gates deploys, CI on every push and daily, and releases; Dependabot; images pinned by digest, actions by SHA, Go 1.27.3 | docs/best-practices.md §4, §7 |
| DL-097 | 2026-10-23 | Every working increment is published (commit, main, relay deploy) and the app installed automatically into /Applications (make -C macos install) | CLAUDE.md Every increment ships |
| DL-099 | 2026-10-24 | Security scanning: a written threat model first (docs/threat-model.md), then Anthropic's Claude Security plugin over the whole repository, run twice; each finding proven by a failing test, then fixed and shipped at once (changes users would see go to the maintainer first) | docs/threat-model.md |
| DL-100 | 2026-10-24 | Deploy security gate adds Semgrep (Swift and Go, plus Latchkey rules), ShellCheck (scripts), and OSV-Scanner (Go modules and Sparkle); Trivy not added | maintainer |
| DL-101 | 2026-10-24 | Anthropic's security-guidance plugin on for every Claude Code session in this repository (checks each edit, turn, and commit); rules in .claude/claude-security-guidance.md | maintainer |
| DL-111 | 2026-10-25 | Second security review (six reviewers, one per trust boundary, checked against the MCP security pages, RFC 9700 and OWASP's MCP Top 10): nothing critical or high open; the remaining medium and low issues fixed test-first | docs/threat-model.md |
| DL-113 | 2026-10-25 | Emailed codes stay 6 digits with no per-visitor limit: guessing spread over many accounts is an accepted risk (the hosted relay only lets listed emails sign up) | docs/threat-model.md |
| DL-122 | 2026-10-25 | Deploys ship only a clean checkout at origin/main; the security checks run before `.env` is read and nothing in it is exported (each key goes only to the command that needs it); a deploy whose relay doesn't answer goes back to the previous image and settings and fails (database migrations are not undone) | deploy/deploy.sh, deploy/lib.sh |
| DL-123 | 2026-10-25 | The relay's host has a DMARC policy of reject with relaxed alignment and CAA records for Let's Encrypt and Sectigo (ZeroSSL), the two authorities Caddy uses | deploy/dns_and_email.py |
| DL-124 | 2026-10-25 | The proxy's access log leaves out the Location response header (pairing and authorization codes) and the Cookie and Authorization request headers; container logs are capped at three 10 MB files | deploy/server/ |
| DL-125 | 2026-10-25 | scripts/private-values-check.sh keeps the relay's host, DNS zone, VM, cloud project and Apple team ID out of tracked files and history; it runs in `make secrets` and before every push from Claude Code | scripts/, CLAUDE.md |
| DL-126 | 2026-10-25 | Tidy also removes built apps under macos/build and disk images of other versions, and fast-forwards the main checkout when it is clean and only behind | scripts/tidy.sh, CLAUDE.md |
| DL-130 | 2026-10-25 | The hosted relay's server disk is copied every night by Google Cloud and kept 14 days (the relay's database: accounts, passkeys, pairings); restore by starting the server from a copy | deploy/backup-schedule.sh |
| DL-131 | 2026-10-25 | The full-access email key is removed from `.env` now that the sending domain is verified; deploys need only the send-only key | deploy/dns_and_email.py |
| DL-137 | 2026-10-25 | The hosted relay's documents name the operator, a contact address, the governing law, and 14-day backups; the values live in the gitignored `.env` | maintainer |
| DL-172 | 2026-10-27 | Replace fosite (the relay's OAuth library; it depends on go-jose v3, which has an unfixed high-rated denial-of-service flaw, GHSA-mgcc-cww5-fp2q, that blocks every deploy) with a ready-made library, not our own code. zitadel/oidc chosen (Apache-2.0, OpenID-certified, maintained, PKCE S256 and refresh tokens; go-jose v4 required at 4.1.6 or later, where the flaw is fixed); go-oauth2/oauth2 rejected (no refresh-token rotation, plain PKCE allowed by default), authlet rejected (GPL-3.0) | (replace; ready-made; pick delegated) |
| DL-188 | 2026-10-31 | The repository is public (whole history; checked first for private values and secrets: none in 316 commits). An Apple Developer ID later doesn't change this: only the signing keys stay private, on the Mac | ("everything public now") |
| DL-226 | 2026-10-27 | Left out of the leftovers work: a scratch shell in a throwaway Linux container, an AI judge of writes, house rules, Finder tags, Endpoint Security, disk snapshots, a separate macOS user, a macOS virtual machine | maintainer |
| DL-231 | 2026-11-01 | Every use case is checked in each screen state (unlocked, locked, lid closed; display asleep but unlocked dropped 2026-11-04) by macos/scripts/state-check/state-check.sh: real Claude Code through the hosted relay on the maintainer's subscription; one email, reply, forward, draft, and two iMessages to the maintainer's own address per state; computer control only presses F12 (no effect in most apps) while unlocked; results in `docs/use-cases.md` | maintainer |
| DL-295 | 2026-11-07 | Notes with checklists, links, or images stay read-only for good (no private-WebKit route) | ("Read only") |
| DL-326 | 2026-11-21 | The relay's server stays shared with hackernews, which is restricted instead: no SSH deploys (the server pulls its public image every 5 minutes), its compose file in this repository, no root or capabilities in its container, its own network with Caddy; the relay shares `latchkey-front` with Caddy only | ("Shared, restrict hackernews", "Server pulls by itself"), docs/threat-model.md "The relay's server" |
| DL-327 | 2026-11-21 | SSH to the relay's server only through Google's IAP tunnel with OS Login; no SSH keys in metadata; the old local accounts locked; deploys go through the tunnel | ("Google's IAP tunnel only"), deploy/harden.sh, deploy/lib.sh `vm_ssh` |
| DL-328 | 2026-11-21 | Intrusion detection for the relay's server: alerts emailed to the maintainer on cloud project changes and IAP use by others (Google's audit logs), and the on-server sentinel (audit rules, SSH and sudo, Docker, ports, processes, modules, daily package check) reporting to Cloud Logging, with a heartbeat and an uptime check; CrowdSec not added | ("Cloud change alerts", "On-host tripwires"), deploy/server/host/sentinel.py, deploy/alerts.py |
| DL-329 | 2026-11-21 | Automatic security updates on the relay's server, Docker's too, with a reboot at 12:00 UTC when an update needs one | ("Auto, nightly window"), deploy/server/host/unattended-upgrades.conf |
| DL-330 | 2026-11-22 | Process: "done" means the requester's conditions (rows marked VERIFIED, NOT VERIFIED, SCHEDULED with evidence, CLAUDE.md); installs once per finished batch and only when Latchkey has been idle 10 minutes (gives up after 30); a security review of the diff before commit for sign-in, browser, Messages, Mail, and queued actions; Constitution X "a tool reports; Claude judges"; the end-of-turn hook stops a turn once when it claims works/done without verified rows; a renamed tool simply breaks open chats | ("Batch + wait for idle", "Yes, before commit", "Both", "just break old chats"), after the research on tool design and agent process (2026-11-22) |
| DL-335 | 2026-11-21 | Removed from the relay's server: crash reports, Ubuntu Pro's timers, LXD's installer, PackageKit, telnet, ftp, Docker's unused extras, boot splash, RAID tools, and tcpdump, strace, netcat, screen, tmux, byobu; switched off: Google's OS Config agent, SFTP, cloud-init after first boot; the old voice backups deleted. sysstat stays | ("Remove it", "Remove attacker toolkit, Switch off cloud-init, Delete old voice backups"), deploy/server/host/setup.sh |
| DL-336 | 2026-11-21 | The relay's VM runs as its own service account (logs, metrics, hackernews's backup bucket only); Google's default account loses Editor; Secure Boot and deletion protection on | Quick wins under the maintainer's "do the quick wins", docs/threat-model.md |
| DL-342 | 2026-11-21 | Claude Code cloud sessions: no worktree there (the VM is the session's own); session start runs `scripts/cloud-setup.sh` and skips tidy.sh, no tidy.sh after a push, the guard unchanged; the private values come from `LATCHKEY_PRIVATE_*` environment variables and a cloud push is refused without them; deploys, Linux releases, installs and live checks stay in a local session on the Mac; the Mac app is built, tested and linted through Latchkey's `shell_run` from a scratch clone (tests with `open`, FR-335), never installed that way | (moving development to cloud sessions: "make this repo work well in Claude Code cloud sessions"), CLAUDE.md "Cloud sessions" |
| DL-344 | 2026-11-23 | Cloud-first: everything happens in Claude Code cloud sessions except what physically needs macOS; the Mac only builds and tests the Mac app. What a cloud session's proxy forbids (tags, releases, deploys, production admin) runs in GitHub Actions, started by a merge to main or repository_dispatch; actions pinned by SHA; jobs that release what servers or the Mac install, deploy, or change infrastructure run in the environments `release`, `production`, `infra` (approval rules optional, the owner's); purkki is never reached by any workflow (supersedes "deploys, Linux releases, installs and live checks stay in a local session" of 2026-11-21) | (2026-11-23, "make the repo cloud-first"), CLAUDE.md, docs/cloud-sessions.md |
| DL-345 | 2026-11-23 | Relay releases: CI publishes the image on every relay change on main and signs it with cosign, keyless; the server's own updater switches to a new `latest` only when it is signed by `relay-image.yml` on main, with a health rollback, as hackernews already updates; no credentials reach the server; `deploy/deploy.sh` only applies configuration | (2026-11-23: "prefer server-side pull, like hackernews"; "have CI sign published images and the updater verify"), docs/threat-model.md |
| DL-346 | 2026-11-23 | Infrastructure changes (relay.env, DNS, email domain, harden.sh) run in the infra workflow as the service account `latchkey-infra` through Workload Identity Federation (GitHub's token, jobs on main in the environment `infra`); `hackernews-admin` for hackernews's admin jobs (SSH through IAP to the VM only); both are expected IAP and server users in the alerts and the sentinel; set up once by the owner with `deploy/gcp-wif-setup.sh` | Decided 2026-11-23, docs/threat-model.md "The relay's server" |
| DL-347 | 2026-11-23 | Linux releases and Mac release numbers are made by workflows on merge to main (`linux-release.yml` signs with the repository secret `SERVER_SIGNING_KEY`; `mac-tag.yml`); tidy.sh no longer deletes branches on GitHub (GitHub deletes merged pull requests' branches) | Decided 2026-11-23 |
| DL-350 | 2026-11-23 | The hosted relay's server and its deployment moved out of this repository (to a private one); this repository keeps the app, its release pipeline and generic self-hosting docs. CI publishes and signs the relay image; hosts pull it and verify the signature. Supersedes the infrastructure workflow above | docs/self-hosting.md |
| DL-351 | 2026-11-23 | No working relay's host name and no Apple signing team are ever written in the repository, only placeholders (example.com and the reserved test names); private-values-check.sh checks where addresses are written (PUBLIC_URL, connector URLs, pairing links, the app's default relay) and the team setting, with no private values, so cloud sessions need no environment variables. Replaces the comparison against the real values (2026-10-25) | ("DO NOT MENTION A WORKING RELAY HOSTNAME IN THE REPO") |
| DL-365 | 2026-11-23 | Anything on the hosted relay's server is done by that server's own agent; other sessions hand the maintainer a self-contained prompt for it | ("anything happening on the VPS happens via the other agent"), docs/cloud-sessions.md |
| DL-367 | 2026-11-24 | The repository never names or describes the hosted server, the feedback intake's included: "the developer's own server, run outside this repository"; the intake's public address stays (relays send to it) | ("Make it generic") |
| DL-421 | 2026-11-26 | Release secrets live in the release Key Vault, not in GitHub: the release jobs of `linux-release.yml` and `mac-tag.yml` fetch them keylessly with the job's identity token (Entra app, trusted only for this repository's environment `release`); no fallback to GitHub secrets. A local `make release` still reads `.env` (supersedes "signs with the repository secret" of 2026-11-23) | (secrets moved to Key Vault), `docs/development.md` "Owner setup" |
| DL-423 | 2026-11-27 | Every consumer reads the secrets it needs from Azure Key Vault itself when it starts; no push, no rendered files, no `.env`, no wrapper tools; an environment variable of the same name wins. One small Go package (`relay/internal/keyvault`, Microsoft's `azidentity` and `azsecrets`) signs in as: `MELISMA_SECRETS_CLIENT_SECRET` set (cloud sessions) an Entra app; `LATCHKEY_KEYVAULT_AUTH=gce` (the hosted relay on its Google VM) an Entra app with the VM's Google ID token; otherwise the Azure CLI's sign-in (`az login`, the Mac). `latchkey-reports` reads `LATCHKEY_REPORTS_KEY` and `LATCHKEY_INTAKE_TOKEN` (replacing the session-start fetch of 2026-11-26), the relay `SMTP_PASSWORD` (`resend-api-key` (the hosts' vault)) when `SMTP_USER` is set without it, and the Mac's `make release` in `linux/` `SERVER_SIGNING_KEY` with `az keyvault secret show` (supersedes "a local `make release` still reads `.env`"). The release workflows are unchanged; the relay's own key, the intake's own token file and other values the apps make stay where they are. No security theatre | (owner's decisions, 2026-11-27), `docs/development.md` "Owner setup", `docs/cloud-sessions.md` |
| DL-425 | 2026-11-28 | The Key Vault tenant, app and vault names come only from the environment, with no built-in values (issue #78): `AZURE_TENANT_ID` on every sign-in, `AZURE_CLIENT_ID` for the client secret and the VM's identity, and `LATCHKEY_KEYVAULT_HOSTS`, `LATCHKEY_KEYVAULT_DEV`, `LATCHKEY_KEYVAULT_RELEASE` for the vaults; a missing one is an error naming the variable. The cloud environment holds them beside `MELISMA_SECRETS_CLIENT_SECRET` (supersedes its "only variable" of 2026-11-26); the hosted relay's `relay.env` and a Mac's shell profile set theirs | (owner's plan, issue #78), `docs/development.md` "Maintainer setup", `docs/cloud-sessions.md` |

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
