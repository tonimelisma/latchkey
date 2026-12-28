# Contract: problem reports (spec 014) — draft

Spec 014.

## Mac → relay: the setting (FR-1400, FR-1403)

The Mac's existing state message gains one field:

```json
{"type": "state", "...": "...", "share_reports": true}
```

`share_reports` absent means false. The relay stores it per account; false drops the account's
waiting reports (FR-1403).

## Relay → Mac: the operator's block (FR-1415a)

The welcome message gains `"reports_blocked": true` when the operator added the block; the app
then says this relay doesn't forward problem reports.

## Relay → intake (FR-1420)

`POST {FEEDBACK_INTAKE_URL}/v1/reports`
- Body: the 4 bytes `LKR1`, then `hpke.Seal(developerKey, HKDFSHA256, ChaCha20Poly1305,
  info="latchkey-report-v1", plaintext)`, KEM `MLKEM768X25519`; at most 5 MB (64 KB before 2026-11-25; an older intake answers 413 to a larger one and
  the relay then sends the report's small version, FR-1451).
- Proof of work: SHA-256 of (SHA-256 of the body, the hour, the nonce as 8 bytes big-endian)
  starts with 20 zero bits; the hour is the current or the previous UTC hour, written
  `2006-01-02T15Z`. The body's own hash is taken once per report, so each try hashes 54 bytes
  and a proof costs about a second of CPU whatever the report's size.
- Headers: `Latchkey-Work-Hour: <the hour>`, `Latchkey-Work-Nonce: <decimal>`.
- Answers: 202 `{"id": "<id>"}`; 400 malformed; 413 too big; 403 bad proof; 429 over the limit;
  503 full.

Plaintext (JSON):

```json
{
  "format": 2,
  "id": "fb_…",
  "at": "2026-11-24T05:45:16Z",
  "summary": "…", "details": "…",
  "client": "Anthropic/ClaudeAI",
  "relay_version": "…",
  "machines": [
    {"named": true, "kind": "mac", "version": "0.8.235", "system": "macOS 27.0.1", "screen": "locked"}
  ],
  "reporter": "3f9a0c1d2b4e5f60"
}
```

`id` (2026-11-24): the id the `feedback` tool gave the AI, so the user's chat and the developer's
list name the same report; the intake's own id (`rep_…`) only addresses the stored copy.

`machines` (format 2, 2026-11-24): each machine the AI named in the tool's `machines` argument,
`named: true`; when it named none (or only names that match no machine), every machine online
at the time, without `named`. Never a machine's name. Format 1 reports (before 2026-11-24) had
one machine's `machine_version`, `system` and `screen` at the top level instead, filled only
when the AI named it or it was the only machine; the developer's command reads both.
A Mac's machine also has `lid`, `closed` or `open`, when the Mac has a lid and said which (FR-673,
2026-11-29), next to `screen`.

Format 3 (2026-11-25, FR-1440 to FR-1451) adds, after `reporter`:

```json
{
  "format": 3,
  "chat": {"sessions": 2, "from": "2026-11-25T03:10:00Z", "to": "2026-11-25T03:41:00Z"},
  "calls": [
    {"time": "…", "tool": "browser_act", "machine": "machine 1", "call_id": "call_…",
     "arguments": {…}, "result": [{"type": "text", "text": "…"}, {"type": "image", "data": "…", "mimeType": "image/jpeg"}],
     "is_error": false, "duration_ms": 1830, "outcome": "ok", "left_out": "",
     "answer_bytes": 48211, "transfer_ms": 12}
  ],
  "relay_log": ["2026-11-25T03:12:01.123Z WARN report not delivered status=503"],
  "parts": [
    {"machine": "machine 1", "answered": true, "note": "", "part": {…the machine's part…}}
  ],
  "left_out": ["the answers of 3 older calls (size)"]
}
```

`chat.how` says how the chat's calls were found: `session` (the connector session), `named: …`
(the chat the AI's app named in `_meta["latchkey/chat"]` or `_meta["com.anthropic/session"]`, FR-1441a), or `app: …` (the
same app's calls of the last 2 hours), followed by `; narrowed to the pages the AI named (…)`
when `feedback`'s `pages` argument left out other chats' pages (FR-1441b; 2026-11-29).

Since 2026-12-28: `automatic: true` when the relay filed the report by itself (FR-1470; then `summary` and `details` are the relay's),
`chat.id`, the same in each report of one chat (FR-1472), and `transcript`, the AI app's side of the chat in the app's own form (FR-1473).

`machines[i]` gains `"label": "machine 1"`, the name every other part of the report uses for it.
A call `left_out` "size" has no `result`. `answer_bytes` and `transfer_ms` (2026-11-29,
FR-1459) are the machine's answer's size as it arrived and how long its frame took at the relay
(left out when 0, under a millisecond). A call whose machine answered after the deadline is
listed twice under one `call_id`: as the AI saw it (`outcome` `timeout`), and with the answer
that came later (`outcome` `late`, `late_ms`: how long after the deadline; FR-1458). The relay's
log holds each of the account's events once, as `<time> EVENT <kind> (<machine label>): <detail>`
(FR-1442). The small version (FR-1451) is format 3 without
`calls`, `relay_log`, `parts` and `transcript`, and with `left_out` saying why.

## AI app → relay: its side of the chat (FR-1473)

In the `_meta` of `tools/call`: `latchkey/chat`, any text of at most 512 bytes that names the chat, on every call. An answer with
`"latchkey/report": "wanted"` in its `_meta` says that a report of the chat will be filed. The app can file it itself when the AI is done, with a call of
`feedback` (`summary`, `details`) that has `latchkey/transcript` in its `_meta`: any JSON, at most 300,000 bytes. Without that call the relay
files the report without the app's side.

## Relay → machine: its part of a report (FR-1443 to FR-1445)

Only to a machine whose hello lists the feature `report_part`. An ordinary `call`, deadline
10 000 ms, tool `latchkey_report_part` (never in a machine's tool list: the relay refuses a
hello or tools message that offers it), arguments:

```json
{"report": "fb_…", "since": 1764040200000, "until": 1764042060000,
 "call_ids": ["call_…"], "pages": ["p4k2"], "max_bytes": 3500000}
```

The `result` has one text content whose text is the part's JSON, at most `max_bytes`:

```json
{
  "log": [{"time": "…", "category": "browser", "error": false, "text": "…"}],
  "calls": [{"call_id": "call_…", "time": "…", "tool": "…", "result": […], "is_error": false, "duration_ms": 0,
             "steps": [{"name": "click script", "at": 310, "ms": 420, "depth": 0, "acts": true, "outcome": "timed out"}]}],
  "pages": [{
    "name": "p4k2", "where": "own" | "safari", "address": "…", "title": "…",
    "source": "<html>…</html>", "source_cut": false,
    "cookies": [{"name": "…", "domain": "…"}, …],
    "storage": {"local": [{"key": "…", "size": 0}, …], "session": […]},
    "drawing": {"visibility": "visible", "hidden": false, "focus": false, "frames_half_second": 30,
                "timer_ticks_half_second": 60,
                "animations": {"running": 2, "finished": 1} | "unreadable",
                "window": "1280x800", "screen": "1512x982", "mac_locked": true, "display_asleep": false},
    "record": [{"time": "…", "kind": "load|response|redirect|commit|finish|fail|request|error|blocked|visibility|ended", "address": "…",
                "method": "GET", "status": 200, "type": "fetch", "ms": 120, "bytes": 5120, "text": "…"}],
    // A request's "text" is its answer's type, "failed: <error domain> <code>", or "no answer yet, or
    // given up by the page"; its "type" ends in "in a frame" for a frame's. A failed promise is an
    // "error" of type "promise". A Safari page's record is its requests from the page's own timing list, each with "time"
    // (when it started, or null when the page gave no usable time).
    "record_dropped": 0,
    "screenshot": {"mimeType": "image/jpeg", "data": "<base64>"}
  }],
  "notes": ["page p9zz isn't open any more"]
}
```

A page's `cookies` are those of its registered site (its other hosts' too, such as a sign-in
host), by name and domain, never a value. `storage` (Latchkey's own browser only) lists the
page's local and session storage keys, at most 100 each and each cut to 100 characters, with
each value's length in characters, never a value; a storage the page may not use is
`"unreadable (SecurityError)"` (the error's name) instead of a list.

A call's `steps` (spec 005 FR-492, Mac only, optional) are the steps it took, in start order:
Latchkey's own fixed name, `at` (ms from the call's arrival), `ms` (absent while it still ran
when answered), `depth` (0 for a step of the call, 1 inside one), `acts` (present and true when
the step may carry out the AI's action) and `outcome` (absent when it ended normally; `error`,
`timed out` or `cancelled`). The relay keeps the part as the machine gave it.

A machine that can't give a part answers an error result with the reason; the relay lists it
with that note. Fields a machine doesn't have are left out.

A Linux server's page (FR-1446c) has `name`, `where` (always `own`), `address`, `title`, `closed` (when it closed, if it did),
`record` and `record_dropped`, and no `source`, `cookies`, `storage`, `drawing` or `screenshot`. Its record's kinds are `load` (type `page` or
`frame`), `commit`, `request`, `blocked`, `error` and `ended`, and of its own: `click`, `key`, `submit`, `invalid` (a field kept the form from being sent),
`keyboard` (got or lost) and `waiting` (what had no answer when Latchkey answered). A refused request's `text` ends in
`error codes: errorKey=_ERR_NO_SUCH_USER` when its answer named any. A page's `secrets`, on either machine, are blanked by the relay and taken out.

## Developer → intake (FR-1423)

With `Authorization: Bearer <developer token>`:
- `GET /v1/reports` → `[{"id", "arrived"}]`, oldest first
- `GET /v1/reports/{id}` → the sealed bytes
- `DELETE /v1/reports/{id}` → 204; the report is gone, nothing kept (FR-1424)
