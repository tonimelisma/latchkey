# Architecture

The overview: the parts, how a call travels, where each part's design lives. Each design doc
starts with `GOVERNS:`, the code it describes; the decisions are the [ADRs](adr/README.md), checked
against [the constitution](adr/0001-constitution.md).

## The parts

```
Claude (web, Desktop, phone)  ──HTTPS, MCP, OAuth 2.1──▶  relay  ◀──outbound WebSocket──  Mac app (menu bar)
                                                        (Go, SQLite)  ◀──outbound WebSocket──  Linux server program
```

- **Relay** (`relay/`, Go, one binary and one SQLite file in a Docker image): the MCP server
  Claude connects to as a custom connector. It signs the Owner in (passkeys), runs the OAuth
  authorization server for Claude's apps, keeps each machine's last state, forwards calls to the
  machine with a deadline, and answers at once for a machine that is away. It stores no tool
  arguments or results in its database ([data model](design/data-model.md)). Design:
  [core](design/core.md); the relay–machine protocol and what Claude sees:
  [agent-protocol](design/contracts/agent-protocol.md), [mcp-surface](design/contracts/mcp-surface.md).
- **Mac app** (`macos/`, Swift, menu bar, signed, Sparkle updates): dials out to the relay and
  runs each tool on the Mac; a root helper (`macos/Helper/`, over XPC) only keeps the Mac awake.
  Each capability is one folder of `macos/App/` with its own design doc (below).
- **Linux server program** (`linux/`, Go, one file run by systemd as the Owner): dials out like
  the Mac and offers Shell and Files; updates itself from signed releases.
  Design: [several machines and Linux servers](design/multi-host.md);
  contract: [server-program](design/contracts/server-program.md).
- **Problem-report intake** (`relay/cmd/latchkey-intake/`, `relay/cmd/latchkey-reports/`): where
  the apps' problem reports go and how the developer reads them.
  Design: [problem reports](design/feedback-intake.md).

## A call, end to end

1. Claude calls a tool on `/mcp` with its bearer token; the relay checks the token and the
   Owner's account, and finds the machine's live connection in its hub.
2. The relay sends the call over that machine's WebSocket with a deadline
   ([ADR 0004](adr/0004-deadlines.md)); no connection, or no answer in time, is answered at once.
3. The machine checks the capability's level (a capability that is off doesn't exist,
   constitution III), runs the tool without disturbing the person at the Mac (constitution IV),
   writes its own trace, and answers.
4. The relay records the call's metadata in its audit and returns the answer to Claude.

## Capabilities

| Capability | Code | Design | Requirements |
|---|---|---|---|
| Connection, pairing, state, keep-awake, menu bar | `relay/`, `macos/App/`, `macos/Helper/` | [core](design/core.md), [quickstart](design/core-quickstart.md) | [core](requirements/core.md) |
| Notes and Messages | `macos/App/Notes/`, `macos/App/Messages/` | [notes-messages](design/notes-messages.md) | [notes-messages](requirements/notes-messages.md) |
| Files | `macos/App/Files/`, `linux/internal/files/` | [files](design/files.md) | [files](requirements/files.md) |
| Shell | `macos/App/Shell/`, `linux/internal/shell/` | [shell](design/shell.md) | [shell](requirements/shell.md) |
| Browser | `macos/App/Browser/` | [browser](design/browser.md) | [browser](requirements/browser.md) |
| Browser tasks with another model | `macos/App/BrowserTask/` | [browser-task](design/browser-task.md) | [browser-task](requirements/browser-task.md) |
| Signing in | `macos/App/SignIn/` | [sign-in](design/sign-in.md), [login-tools](design/contracts/login-tools.md) | [sign-in](requirements/sign-in.md) |
| Computer control | `macos/App/Computer/` | [computer-control](design/computer-control.md) | [computer-control](requirements/computer-control.md) |
| Calendar, Reminders, Contacts, Location and Maps | `macos/App/Calendar/` and the others | [calendar-reminders-contacts-location](design/calendar-reminders-contacts-location.md) | [calendar-reminders-contacts-location](requirements/calendar-reminders-contacts-location.md) |
| Mail | `macos/App/Mail/` | [mail](design/mail.md), [mail-tools](design/contracts/mail-tools.md) | [mail](requirements/mail.md) |
| WhatsApp | `macos/App/WhatsApp/` | [whatsapp](design/whatsapp.md) | [whatsapp](requirements/whatsapp.md) |
| Browser container | `linux/browser/`, `linux/internal/browser/`, `linux/internal/logins/` | [linux-browser](design/linux-browser.md) | [linux-browser](requirements/linux-browser.md) |
| Several machines, Linux servers | `linux/` | [multi-host](design/multi-host.md) | [multi-host](requirements/multi-host.md) |
| Relay setup | `docs/setup-with-claude.md`, `relay/cmd/relay/` | [easy-relay-setup](design/easy-relay-setup.md) | [easy-relay-setup](requirements/easy-relay-setup.md) |
| Problem reports | `relay/internal/intake/` | [feedback-intake](design/feedback-intake.md) | [feedback-intake](requirements/feedback-intake.md) |

## Testing and shipping

- Tests in layers (fast, integration, the sandbox Mac, evals, the requester's conditions):
  [test strategy](design/test-strategy.md); end-to-end checks and evals:
  [e2e-evals](design/e2e-evals.md).
- CI (`.github/workflows/ci.yml`) gates every merge; each merge to main releases what changed:
  the Mac app (`mac-tag.yml`: `Latchkey.dmg`, Sparkle's zip and feed), the Linux program
  (`linux-release.yml`: signed binaries, `SHA256SUMS`, provenance attestations) and the relay
  image (`relay-image.yml`, cosign keyless) ([ADR 0180](adr/0180-releases-run-after-ci-passes-on-main.md)).
- Running a relay: [self-hosting](self-hosting.md); what is protected and from whom:
  [threat model](threat-model.md).
