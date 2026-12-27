# Developing Latchkey

Latchkey is in testing (version 0.8): every capability is built and checked live on a real Mac.
Every installed version is also the public download (GitHub release `mac-<x.y.z>`, asset
`Latchkey.dmg`; `macos/scripts/publish.sh`, run by `script/release` and by
`make -C macos install`), with Sparkle's update archive and feed (spec 001 FR-072). It is signed for
development, not notarized, so a downloaded copy opens after System Settings → Privacy &
Security → Open Anyway, once per version. The relay's image is published
at `ghcr.io/tonimelisma/latchkey-relay` ([self-hosting.md](self-hosting.md)). Open work: GitHub issues.
How the product works: [how-it-works.md](how-it-works.md).


| Part | Where | Commands |
|---|---|---|
| Relay (Go) | `relay/` | `make test`, `make lint`, `make run`, `make security`, `make script-tests` |
| Linux server program (Go) | `linux/` | `make test`, `make lint`, `make test-linux` (every test on Debian with systemd in Docker), `make check` (end to end: relay, pretend Mac, the program installed in a container, a real MCP client); releases by `script/release` |
| Mac app and helper (Swift) | `macos/` | `make test`, `make lint`, `make run`, `make dmg`, `make install` (the newest release tag: build, install into Applications, start, and fail if the update lost the pairing; the Mac's updater runs it for each new tag), `macos/scripts/readme-shots.sh` (redraws the app's pictures in docs/images) |
| End-to-end checks (spec 015) | `relay/cmd/e2e`, `relay/e2e/` | in `script/ci`: the changed capabilities checked with a real MCP client through a private relay |
| Relay image | `scripts/release-images.sh` | publishes and signs `ghcr.io/tonimelisma/latchkey-relay` for every relay change on main (`script/release`); hosts that verify the signature pull it (the hosted relay's server is documented in the maintainer's private operations repository: CLAUDE.md, "Production") |

## How this repo is organized

Work starts as research and requirements and flows downward; code is the last step, not the
first (CLAUDE.md, "Where docs live"). `docs/index.md` maps every doc.

```
CLAUDE.md                       Instructions for every session (AGENTS.md is a link to it).
docs/requirements/<area>.md     What each capability does: EARS requirements with stable IDs.
docs/design/<area>.md           How each part is built (GOVERNS: its code); contracts/ for protocols.
docs/adr/                       One record per decision; 0001 is the constitution.
docs/research/                  Dated research behind the designs.
relay/                          The relay (Go). `make test`, `make run`.
macos/                          The Mac app and its helper (Swift, XcodeGen). `make test`, `make run`.
linux/                          The Linux server program (Go). `make test`, `make test-linux`.
script/                         The checks and the process (ci, release, stage, process-check, pr-check).
scripts/                        Release, cleanup and session-setup scripts and their tests.
SECURITY.md                     How to report vulnerabilities.
```

Personal deployment details (the hosted relay's address, server, signing team) live only in
gitignored files: `.env`, macos/Config/Local.xcconfig and `.private-values`, one value per line that
`script/private-check` must never find in a commit (other addresses, private projects' names). Latchkey's tools and the relay read
their secrets from Azure Key Vault when they run (below), never from a file in the repository.

## Maintainer setup

One-time steps for whoever runs the releases; the vault, tenant and identity details live in the
private repositories that manage them, not here.

- Release secrets live in an Azure Key Vault, never in GitHub. `script/release` reads them when it runs, with
  `az login`, from the vault `LATCHKEY_KEYVAULT_RELEASE` names: `latchkey-server-signing-key` (the Linux
  program), `latchkey-sparkle-private-key` (the Mac app's updates; Sparkle's `generate_keys -x`, whose
  public key goes into `SPARKLE_PUBLIC_ED_KEY` in `macos/Config/Base.xcconfig`, public and committed) and
  the key `latchkey-image-signing` (the images), which signs inside the vault and can't be read. It
  is an EC P-256 key; its public half is committed in `relay/` as `image-signing-key.pub`.
- The Mac app is signed with the "Apple Development" certificate in the login keychain of the Mac
  that releases (keep a backup of it and its key; renew it before it expires), and
  macos/Config/Local.xcconfig names its team. Another certificate would cost every installed copy
  its permissions.
- Publishing needs `gh auth login` with the scopes `repo` and `write:packages`.
- The ruleset on main requires the status `CI gate`, from any source: `script/stage pre-merge` sets it.
- Every other consumer reads its secrets from Key Vault itself when it runs; an environment
  variable of the same name wins when set (`relay/internal/keyvault`). The code holds no tenant,
  app or vault: the environment names them, and a missing one stops the tool with an error that
  names the variable (never a value).

  | Variable | Used by | What it is |
  |---|---|---|
  | `AZURE_TENANT_ID` | every sign-in | the Entra tenant |
  | `AZURE_CLIENT_ID` | the client secret and the certificate (not `az login`) | the Entra app that signs in |
  | `MELISMA_SECRETS_CLIENT_SECRET` | cloud sessions | that app's client secret; when set, it is the sign-in |
  | `LATCHKEY_KEYVAULT_AUTH=certificate` | a relay on a server | sign in as `AZURE_CLIENT_ID` with a certificate |
  | `AZURE_CLIENT_CERTIFICATE_PATH` | the certificate | the PEM file with the app's private key and certificate |
  | `LATCHKEY_KEYVAULT_HOSTS` | the relay | the vault with `resend-api-key` (its `SMTP_PASSWORD`) |
  | `LATCHKEY_KEYVAULT_DEV` | `latchkey-reports` | the vault with `latchkey-intake-developer-token` |
  | `LATCHKEY_KEYVAULT_RELEASE` | `latchkey-reports`, `script/release` | the vault with `latchkey-reports-private-key` and the release keys (above) |

  With neither the client secret nor `LATCHKEY_KEYVAULT_AUTH`, the sign-in is the Azure CLI's (`az login`). On a
  Mac, export `AZURE_TENANT_ID`, `LATCHKEY_KEYVAULT_DEV` and `LATCHKEY_KEYVAULT_RELEASE` in the
  shell's profile (for example `~/.zshenv`) before running `latchkey-reports` or
  `script/release`. Cloud sessions sign in with the
  client secret their environment holds (`docs/cloud-sessions.md`). The hosted relay, with
  `SMTP_USER` set and no `SMTP_PASSWORD`, reads its email key at startup, signing in as
  `LATCHKEY_KEYVAULT_AUTH` says; its settings (that, `AZURE_TENANT_ID`, `AZURE_CLIENT_ID`,
  `AZURE_CLIENT_CERTIFICATE_PATH`, `LATCHKEY_KEYVAULT_HOSTS`)
  live in the repository that runs that server.
