# 0245. Production is investigated through the private sampo repository

- Status: accepted
- Date: 2026-12-25

## Context and problem

The hosted relay and the problem-report intake moved to another server, documented in the private
repository `tonimelisma/sampo`.
[ADR 0225](0225-production-is-investigated-through-the-private-pilvi-repository.md) sends sessions to
the old server's repository. This ADR replaces it.

## Decision drivers

- Those of ADR 0225: read production instead of guessing, put no host fact in this public
  repository, and keep the server's changes in its own repository.

## Considered options

### A session signs in through the sampo repository (chosen)

- Good: one approval gives a key that expires after an hour and can only read.
- Bad: the approval needs the maintainer.
- Failure modes: a session that copies a host fact into this repository; the privacy review and
  CLAUDE.md's Production section forbid it.

### Read the server through Latchkey's own tools

- Bad: every read is a permission prompt.

## Decision

CLAUDE.md's "Production" section: a session investigating production attaches `tonimelisma/sampo`,
uses the `sampo` cloud environment and signs in as its CLAUDE.md says, before guessing or asking
anyone. Changes to the server go through that repository. No host fact and no log content is copied
into this repository, its issues, pull requests or commits.

## Consequences

- The relay image's signing identity (`relay-image.yml` on `refs/heads/main`) is unchanged: the
  server's updater verifies exactly that.

## Confirmation

Review rule: the privacy review of every commit's staged diff (CLAUDE.md, "Privacy review"); no test
can know the host facts without containing them.

## Retirement proof

The server moves again, or is retired.

## Reversal plan

Restore ADR 0225's rule in CLAUDE.md, `docs/cloud-sessions.md` and `docs/commands.md`.
