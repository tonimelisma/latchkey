# 0225. Production is investigated through the private pilvi repository

- Status: superseded by [ADR 0245](0245-production-is-investigated-through-the-private-sampo-repository.md)
- Date: 2026-11-29

## Context and problem

The hosted relay and the problem-report intake run on a server whose setup lives in the
private repository `tonimelisma/pilvi`. Until now this repository said that anything on that
server is done by the server's own agent, and a session that needed something there wrote a
prompt for the maintainer to carry over (DL-365 in
[ADR 0198](0198-decision-log-the-hosted-relay-its-server-and-secrets.md)). That made every
question about production (did the deploy land, what do the logs say) a round trip through the
maintainer, and sessions guessed instead. This ADR replaces DL-365.

## Decision drivers

- Don't guess: production's logs, health and the updater's view of a deploy are facts a
  session can read.
- This repository is public: no host fact may land in it.
- Changes to the server stay reviewable in one place, its own repository.

## Considered options

### A session signs in through the pilvi repository itself (chosen)

- Good: the session attaches `tonimelisma/pilvi`, uses the `pilvi` cloud environment and signs
  in as its SYSTEM.md, "Access", says; it reads production directly and may change the server
  through pilvi's files and apply scripts.
- Bad: the sign-in needs the maintainer's approval of an hourly credential.
- Failure modes: a session that copies a host fact into this repository; the privacy review
  and CLAUDE.md's Production section forbid it.

### Keep handing the maintainer a prompt for the server's own agent

- Bad: slow, and every answer about production arrives second-hand.

## Decision

CLAUDE.md's "Production" section: production runs on a server documented in the private
repository `tonimelisma/pilvi`. A session investigating production attaches that repository,
uses the `pilvi` cloud environment and signs in as its SYSTEM.md says, before guessing or
asking anyone. Changes to the server go through pilvi's files and apply scripts. No host fact
(addresses, hostnames, units, paths, project or account names beyond the repository's name) and
no log content is copied into this repository, its issues, pull requests or commits.

## Consequences

- The relay image's signing identity (`relay-image.yml` on `refs/heads/main`) is unchanged:
  the server's updater verifies exactly that.
- Never through Latchkey's own shell: the server is reached only as pilvi documents.

## Confirmation

Review rule: the privacy review of every commit's staged diff (CLAUDE.md, "Privacy review");
no test can know the host facts without containing them.

## Retirement proof

The server moves somewhere this repository can document publicly, or is retired.

## Reversal plan

Restore DL-365's rule in CLAUDE.md and `docs/cloud-sessions.md`.
