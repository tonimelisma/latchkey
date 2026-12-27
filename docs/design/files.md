# Files: design

GOVERNS: `macos/App/Files/`, `linux/internal/files/`, `linux/internal/agent/transfer.go`, `relay/internal/transfer/`, `relay/internal/mcpserver/files.go`

Spec 003's plan. What it must do: [requirements/files.md](../requirements/files.md). Each decision Dn is an ADR, linked
where the decision stood.

Derived from `docs/requirements/files.md`; evidence and low-level choices in `docs/research/2026-10-22-files.md`.

## D1. Tools

Decision record: [ADR 0042](../adr/0042-tools.md).

## D2. Reading

Decision record: [ADR 0043](../adr/0043-reading.md).

## D3. Changing

Decision record: [ADR 0044](../adr/0044-changing.md).

## D4. Search

Decision record: [ADR 0045](../adr/0045-search.md).

## D5. Levels and setup

Decision record: [ADR 0046](../adr/0046-levels-and-setup.md).

## Whole files

Decision record: [ADR 0255](../adr/0255-whole-files-move-over-https-beside-the-connection.md). The messages:
[agent protocol](contracts/agent-protocol.md), "File transfers"; what an app sees:
[MCP surface](contracts/mcp-surface.md), "Whole files".

```
app ── GET /files/<token> ──▶ relay ── call latchkey_transfer ──▶ machine (WebSocket)
app ◀══════ bytes ═════════ relay ◀═ POST /agent/v1/transfers/<id> ═ machine (HTTPS)
```

- **The relay** (`relay/internal/transfer/`) holds the addresses in memory, so a restart ends them. A
  request at one calls the machine, waits for its HTTPS request, and copies from one to the other: the
  slower end sets the pace. It answers the app only once the machine's first byte is there, so an early
  refusal still has a status. `end` reaches transfers by address and by whether they run, since an address can
  expire under a running one.
- **Sending** (`linux/internal/files/whole.go`, `macos/App/Files/WholeFiles.swift`): the version is made of what
  the file system says of the file, its change time included, which no program can set back. The file is
  opened once and looked at again before its last bytes go, so a change on the way is noticed.
- **Receiving**: a part file in Latchkey's own folder, readable by the user only, which Files refuses to every
  tool. After the check it gets its name in one step, by rename, or by copy and rename when the
  destination is on another disk. Without `overwrite` that step fails if a file has come there meanwhile.
- **Rules**: both directions use what the other Files tools use: the level, Latchkey's own files and, on a
  server, the sign-ins. They are checked at the tool's call and again at each transfer.

## Testing (Constitution VII)

Tests against a temporary folder: read text, PDF (made with PDFKit), RTF, image; offset paging;
search through a fake runner for `mdfind` and one real `mdfind` call on a temporary file;
write/overwrite rules; edit exactly-once; move/copy refusals; trash puts the file in the Trash
(checked, then removed from the Trash by the test); tool list per level. Own files (FR-210): a
stand-in data folder, settings, and app in the temporary folder; every change refused, also by
other letter case, `..`, and links; reads and other apps' settings still work.

## Constitution check

| Article | Status |
|---|---|
| I. Outbound only | Pass: no change |
| II. Fail fast | Pass: deadlines on every tool; cloud downloads capped at 20 s, a stuck one cancelled |
| III. Disabled means nonexistent | Pass: tools per level |
| IV. Good macOS citizen | Pass: Full Disk Access granted by the Owner; Trash, never erase |
| V. Self-hostable | Pass: whole files pass through the relay itself; nothing to add |
| VI. Store the minimum | Pass: no index or copies kept; Spotlight is the system's; the relay keeps no byte of a file |
| VII. Test-first | Planned above |
| VIII. Simplicity | Pass: Foundation, PDFKit, mdfind; no new dependencies |
| IX. Open source | Pass |
