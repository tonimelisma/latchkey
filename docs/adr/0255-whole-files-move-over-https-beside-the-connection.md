# 0255. Whole files move over HTTPS beside the connection, with MCP's files extension

- Status: accepted
- Date: 2026-12-26

## Context and problem

Claude could read a file's text and write text, but a connected app could not get a file as it is
or put one on a machine: a PDF, a photo or a 100 MB archive, unchanged, with a broken
transfer never looking finished. Requirements: FR-230 to FR-238
([requirements/files.md](../requirements/files.md)), and the Linux browser's saves and uploads,
FR-1740 to FR-1744 ([requirements/linux-browser.md](../requirements/linux-browser.md)).

## Decision drivers

- The bytes are right: size and SHA-256 are checked, a file changed on the way is noticed, a half
  file never has the real name.
- The relay stores no file ([ADR 0001](0001-constitution.md) VI), and a machine only dials out (I).
- A big file never delays another call (II).
- Both directions, on Macs and Linux servers, on a self-hosted relay without anything added.
- It works in Claude's own apps once they can use it, and rests on a standard that lasts.

## Considered options

Rated 1 (poor) to 5 (good) for: right bytes, privacy, no delay, both directions on both systems,
Claude's apps, self-hosting, standard.

### A. Base64 pieces in tool results (25 of 35)

- Good: works in every client today.
- Bad: every byte passes through the model's context, so a few MB is the practical end, and the model has
  to put the pieces together without a mistake.
- Failure modes: a lost or repeated piece gives a wrong file nobody notices.

### B. MCP resources (19 of 35)

- Good: part of the core protocol.
- Bad: read only, whole and base64; no way to put a file.
- Failure modes: a big file fills a message, or is cut.

### C. The relay or a cloud store keeps the file for a while (23 of 35)

- Good: both ends can come and go.
- Bad: the owner's files lie on a server, encrypted or not; a self-hoster needs the space or an account.
- Failure modes: a clean-up that fails leaves files behind.

### D. The files extension, streamed through the relay (32 of 35, chosen)

- Good: the tool's answer carries an address, the app fetches or sends the bytes itself, and the relay
  passes them on as they come.
- Bad: the extension (`io.modelcontextprotocol/files`) is a draft, so its format can change.
- Failure modes: a transfer breaks off, and both ends see it: the app gets fewer bytes than announced, the
  machine deletes its part.

## Decision

D. The WebSocket carries only the request, as a call of a reserved tool; the machine answers with an
HTTPS request of its own to the relay, which joins it with the app's. Everything that knows the
extension's format is in `relay/internal/mcpserver/files.go`, so a change of the draft stays there.

- `files_get` and `files_put` are shown only to apps that can use them. Claude's apps move files only
  for connectors from its directory, so they aren't shown the two tools (III): there they could only
  fail.
- A machine lists the two tools in a field of their own (`file_tools`). A relay from before this ignores
  it; in the list it knows, it would show Claude tools it can't run.
- An address works for one file, for an hour (30 minutes for a file to send), and ends when the app's
  access does, in the middle of a transfer too.
- On a Linux server the browser uses the same rules: what a page saves goes to Downloads when Files
  may write, and an upload follows what Files may read.

## Consequences

A file of up to 2 GB moves without a copy on the relay. A relay behind a proxy needs one that passes
large bodies on as they come, and whose access log is not kept longer than needed: the addresses
stand in it (they stop working within the hour).

## Confirmation

`relay/internal/server/files_test.go`, `relay/internal/transfer/`, `linux/internal/files/whole_test.go`,
`linux/internal/agent/transfer_test.go`, `linux/internal/browser/saves_test.go` and
macos/Tests/WholeFilesTests.swift, among them 100 MB both ways with the same SHA-256.

## Retirement proof

Show that MCP's files extension was withdrawn or replaced, or that no app that isn't Claude's uses
the tools and Claude's apps never will.

## Reversal plan

Remove the two tools from the machines' lists; the relay then shows nothing. The transfer package, the
reserved tool and the `file_tools` field go with it. No stored data depends on them.
