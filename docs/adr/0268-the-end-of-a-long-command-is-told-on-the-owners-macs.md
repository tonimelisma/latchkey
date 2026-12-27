# 0268: The end of a long command is told on the owner's Macs

- **Status**: Accepted
- **Date**: 2026-12-27

## Context

The AI often starts a build or a backup and the chat ends before it does. The maintainer asked to be told at the end, for the Mac and for
servers (2026-12-27). A server has no screen.

## Decision

A command that ran for 5 minutes or longer and ended by itself is told in a notification: on the Mac by the app, for a server by a new
message `command_finished`, which the relay passes to the owner's Macs that are online as a `notice` (FR-340, FR-1037). 5 minutes is
longer than any call may wait (3 minutes), so the AI has not just been given the end. The relay says in its `welcome` that it takes
the message.

## Alternatives

- **An email**: reaches the owner anywhere, but puts what ran on their server into mail.
- **Telling a Mac that was away later**: the relay would have to store command lines, which it never does (Constitution VI).
- **Every command that outlives its call**: many are short, and notifications nobody reads hide the others.

## Consequences

- With every Mac away, nobody is told of a server's command; `latchkey activity` has it.
- The relay sees one more line of what runs on a server. It already passes every command on to it.
