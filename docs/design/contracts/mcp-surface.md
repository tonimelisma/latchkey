# Contract: what the AI sees

Spec 001.

## Connector URL

```
https://<relay>/mcp
```

The Owner adds this once, as a custom connector, in their AI service's settings. Every user of
a relay uses the same URL; the OAuth token identifies the Owner and therefore their machines (spec 010).

## HTTP endpoints

| Path | Purpose | Called by |
|---|---|---|
| `POST/GET/DELETE /mcp` | MCP Streamable HTTP | The AI app or its service's servers |
| `GET /.well-known/oauth-protected-resource` and `/.well-known/oauth-protected-resource/mcp` | RFC 9728 metadata | The same |
| `GET /.well-known/oauth-authorization-server` | RFC 8414 metadata | The same |
| `GET /authorize` | Sign-in and consent page | The Owner's browser (any device) |
| `POST /token` | Code exchange, refresh (`application/x-www-form-urlencoded`) | The same |
| `POST /register` | Dynamic client registration (`application/json`); off unless the operator allows every client host (below) | Clients that can't publish a metadata document |
| `POST /revoke` | Token revocation | Clients |
| `GET/HEAD/PUT /files/{token}` | A file's bytes, at an address a tool gave ("Whole files") | The app the AI runs in |
| `GET /terms`, `GET /privacy` | Terms of service and privacy policy; `404` unless the operator set `OPERATOR_NAME` and `OPERATOR_CONTACT` (FR-193) | Anyone's browser |

## Unauthenticated request to /mcp

```http
HTTP/1.1 401 Unauthorized
WWW-Authenticate: Bearer resource_metadata="https://<relay>/.well-known/oauth-protected-resource/mcp", scope="mcp offline_access"
```

The status must be 401; Claude ignores `WWW-Authenticate` on other statuses. A bearer value that
is not a live access token (expired, revoked, unknown, or a refresh token: those are for
`POST /token` only; security scan, 2026-10-24) gets the same 401 with `error="invalid_token"`
first, as RFC 6750 section 3.1 says, so the client refreshes its token (FR-040a):

```http
HTTP/1.1 401 Unauthorized
WWW-Authenticate: Bearer error="invalid_token", resource_metadata="https://<relay>/.well-known/oauth-protected-resource/mcp", scope="mcp offline_access"
```

## Protected resource metadata

```json
{
  "resource": "https://<relay>/mcp",
  "authorization_servers": ["https://<relay>"],
  "scopes_supported": ["mcp", "offline_access"],
  "bearer_methods_supported": ["header"]
}
```

`resource` must equal the connector URL exactly.

## Authorization server metadata (required fields)

```json
{
  "issuer": "https://<relay>",
  "authorization_endpoint": "https://<relay>/authorize",
  "token_endpoint": "https://<relay>/token",
  "registration_endpoint": "https://<relay>/register",
  "revocation_endpoint": "https://<relay>/revoke",
  "response_types_supported": ["code"],
  "grant_types_supported": ["authorization_code", "refresh_token"],
  "code_challenge_methods_supported": ["S256"],
  "token_endpoint_auth_methods_supported": ["none", "client_secret_post", "client_secret_basic"],
  "client_id_metadata_document_supported": true,
  "scopes_supported": ["mcp", "offline_access"],
  "authorization_response_iss_parameter_supported": true
}
```

With a list in `ALLOWED_CLIENT_HOSTS` there is no
`registration_endpoint`, and `token_endpoint_auth_methods_supported` and
`revocation_endpoint_auth_methods_supported` are `["none"]`. The metadata above is what the relay
serves by default and with `ALLOWED_CLIENT_HOSTS=*`. `client_id_metadata_document_supported: true` and `none`
are always there: they make Claude identify itself with a metadata document.

Where the operator has set `OPERATOR_NAME` and `OPERATOR_CONTACT` (FR-193), the metadata also
carries the two RFC 8414 fields below; otherwise neither appears.

```json
{
  "op_tos_uri": "https://<relay>/terms",
  "op_policy_uri": "https://<relay>/privacy"
}
```

## Which clients are accepted (FR-180 to FR-185)

`ALLOWED_CLIENT_HOSTS` is a comma-separated list of exact host names; empty (the
default) or `*` alone means any host. With a list:

- `client_id` must be an HTTPS metadata document URL whose host is on the list (lowercase, IDNA
  ASCII form, exact match, no subdomains; the port is ignored). Claude's are
  `https://claude.ai/oauth/mcp-oauth-client-metadata` (web, Desktop, mobile, Cowork) and
  `https://claude.ai/oauth/claude-code-client-metadata` (Claude Code).
- Every redirect URI in the document must be on a listed host or on a loopback host.
- A client that fails either rule is answered `401` `invalid_client` with
  `error_description` ending in "This relay only accepts apps from <hosts>.", at `/authorize` as a page in the browser with
  no redirect, and at `/token` as JSON. The relay makes no request to a host that isn't listed.
- `POST /register` answers `403`:
  `{"error":"access_denied","error_description":"This relay only accepts apps from <hosts>. Registering a client is turned off; identify the client with a client ID metadata document."}`
- Clients stored under a wider list, with their codes and tokens, are deleted at start and daily.

## Which addresses may call (FR-185a to FR-185c)

Each account's Owner can limit `/mcp` to the addresses AI services publish and to their own
([ADR 0261](../../adr/0261-the-owner-limits-which-ai-services-can-connect.md)). The relay checks the
client's address on every request, after the token. A request from another address is answered `403`
with a sentence saying that the Owner limited it; a setting that can't be read is answered `500`.
`/authorize` runs in the Owner's own browser and `/token` gives nothing that works without `/mcp`, so
neither is limited; nor are the one-time file addresses, which an AI service's sandbox fetches from
elsewhere.

## Authorization responses

`GET /authorize` always shows the consent page (after sign-in if needed); nothing is approved
without the Owner pressing Allow, however often the same client was allowed before (FR-049a).
The redirect back to the client carries `code`, `state`, `scope`, and `iss` (RFC 9207, the
relay's issuer, exactly as in the metadata); an error redirect carries `error`,
`error_description`, `state`, and `iss`. A client that checks `iss` must find the issuer it
started with.

## Client metadata documents

A `client_id` that is an HTTPS URL with a path is fetched from public addresses only, at most 64
KiB, within 5 s. The document is cached for its `Cache-Control: max-age`, at least 5 minutes
(also with `no-store`) and at most 24 hours. If a refresh fails, the previous copy is used for up
to 7 more days and the URL is not fetched again for 5 minutes. A document that can't be used is
answered with `invalid_client` and no detail about the fetch.

## Redirect URIs accepted

A redirect URI must be listed in the client's CIMD document or DCR registration (and, with a
list of allowed client hosts, be on one of them or on a loopback host). For loopback
URIs (`http://localhost`, `http://127.0.0.1`, `http://[::1]`) the port is ignored, since Claude
Code picks a new port each time. In practice:

- `https://claude.ai/api/mcp/auth_callback` (claude.ai web, Desktop, mobile, Cowork)
- `http://localhost:<any>/callback` and `http://127.0.0.1:<any>/callback` (Claude Code)

Registered redirect URIs must be `https`, or `http` on a loopback host. The consent screen shows
the redirect URI's host, and names the client by its `client_name` followed by the host the relay
checked: the metadata document's host for a CIMD client (its client ID), otherwise the redirect
URI's host, e.g. "Claude (claude.ai)". A client's name alone is never shown, since anyone can
register one called "Claude". Hosts are shown in ASCII (`xn--` form for internationalized
names); the name loses control and formatting characters and brackets of every kind (ASCII and
all other Unicode opening and closing punctuation) and is cut to 60 characters.

## One approval, one grant (FR-190, FR-191)

Each Allow on the consent page creates one grant: the code, the access tokens, and the refresh
tokens that descend from it. The relay keeps, per grant, what the consent page showed (name,
checked host, where the approval was sent back to), when it was approved, and when it was last
used (written at most once a minute). The Owner can remove one grant on the account page or in
the Mac app; its tokens and codes are deleted, so the next request with them gets the `401`
above and a refresh gets `invalid_grant`, and its open MCP sessions are closed. Other grants,
also of the same client ID, are not touched.

## Suspended accounts (FR-196)

While the relay's operator has suspended an account, every token of the account is gone and
`/mcp` answers the `401` above; `/authorize` leads to the sign-in page, which refuses the
account with a message naming the operator's contact address when one is set.

## Token endpoint behavior

- Responds within 2 s in normal operation (Claude allows 10 s, 30 s for refresh).
- Invalid or expired refresh token: `400` with `{"error": "invalid_grant"}`.
- An authorization code works once. Presented again, or by two requests at once, it gets
  `400` `invalid_grant`, and the tokens issued for it stop working (FR-096).
- Refresh rotates the refresh token and returns the new one in the same response.

## Tools

Since spec 010 the tool list is the union of the account's paired machines' last reported lists
(FR-013; spec 010 FR-1004, plan D2), plus the relay's own `machines` and `feedback` tools while at least
one machine is paired. With nothing paired the list is empty. (Until spec 010: the one Mac's list,
and no relay tool; the 2026-10-22 status tool stays withdrawn.)

- A name offered by one kind of machine: that kind's definition, from its most recently seen
  machine. Offered by Macs and Linux servers with different definitions: one tool whose
  description is "On a Mac: …" then, after a blank line, "On a Linux server: …"; the input
  properties united (a property only one kind has ends its description with "(Mac only)" or
  "(Linux servers only)"; enum values united; required only what both require); read-only and
  idempotent only if both are, destructive and open-world if either is; the longer deadline;
  the output schema only if both are equal.
- Every machine tool gets the optional property `machine` (string): "The machine to use, by name,
  as the machines tool lists it. Leave it out when only one machine offers this tool." The relay
  removes it before forwarding.
- Every tool, the relay's own included, gets the required property `caller` (string; FR-637a,
  2026-12-10): which AI app is calling, on which computer, for what. The relay removes it before
  forwarding and answers a call without it all the same.
- `feedback` (2026-11-16, FR-690 to FR-692): `summary` (string, required), `details` (string,
  required), `machine` (string, optional). Answered by the relay, whether or not a machine is
  online: the report is kept sealed and sent to the account's Macs that understand it (see the
  agent protocol). Answer: "Thank you: the report is kept for the owner to investigate (fb_…).
  Carry on with the user's task." An empty summary is an error ("Give a summary: one line saying
  what went wrong."). Summary cut at 500 characters, details at 20,000, machine at 200.
- `machines` (read-only, no arguments) answers in text only (structured content would hide it in
  Claude's apps):

```
Your machines (2):
- Sam's MacBook Pro · Mac (Latchkey 0.8.109, macOS 26.1) · online · 64% battery, on battery power · keep-awake on · offers: shell_run, notes_find, …
- homeserver · Linux server (Latchkey 0.1.2, Debian GNU/Linux 12 (bookworm)) · online · up 12 days · offers: files_change, files_find, files_read, shell_check, shell_run
Pass a machine's name as machine when more than one offers a tool.
```

An offline machine shows "offline, last seen 3 hours ago" (or "offline, never connected"); a
machine with every capability off shows "offers no tools (all turned off on it)" (since
2026-11-03 a Mac never does: it always offers `latchkey_log`, below, as a Linux server does).

### `latchkey_log`: Latchkey's own log on a Mac (FR-662 to FR-665, plan D26)

Offered by every Mac whatever its capabilities' levels; refused while paused like every call.
Read-only (`readOnlyHint: true`), deadline 10 s. Linux servers offer it too, with their own
categories (spec 010 FR-1052 to FR-1056, contracts/server-program.md); the relay's union gives
the description a part per kind and the enum both kinds' values.

- Input (both optional): `lines`, a whole number from 1 to 1000 (default 200), the newest that
  many; `category`, one of `app`, `connection`, `keepawake`, `helper`, `power`, `permissions`,
  `setup`, `pause`, `pairing`, `activity`, `audit` (`EventCategory`, without `leftovers`).
- Lines: only the app's own events marked as written to macOS's log in public (FR-620,
  FR-663); never the AI's calls, never an event recorded with `systemLog: false`, never an event
  from before the mark (2026-11-03). From the activity log; when it can't be opened or read,
  this launch's lines from memory (at most 1000), and the header says so.
- Answer: one text block; `isError` only for a bad argument.

```
Latchkey's own log on this Mac (Latchkey 0.8.104): the newest 3 lines, newest last; times in America/Los_Angeles (UTC-08:00).
2026-11-03 14:02:11 connection ERROR: Closed (1006): the network went away
2026-11-03 14:02:12 power: Woke
2026-11-03 14:02:13 connection: Connected
```

With a category the header says "Latchkey's own connection log …". Nothing yet: "Latchkey's
log on this Mac has no lines yet." (or "no connection lines"). Without the activity log the
header adds "Latchkey's activity log isn't available at this launch, so these are only the lines
since Latchkey started." The newest lines that fit within 40,000 characters are shown; then
"N older lines left out to keep the answer short; ask for fewer lines or one category." A line
break inside an event's text becomes a space; one line is cut at 2000 characters. Bad
arguments: "lines must be a whole number from 1 to 1000.", "category must be one of: app, …
(got "x")."

The `initialize` result carries these instructions: "Latchkey reaches the owner's own machines:
Macs and Linux servers. The machines tool lists them, whether each is online, and what each
offers. When more than one machine offers a tool, pass the machine's name as machine; when only
one does, leave it out. Every answer ends with the answering machine's state and the other
machines. Whenever anything done with Latchkey didn't fully work (an error, no response, a wrong
answer, a workaround, or giving up), file a report with the feedback tool before answering the
user." (the last sentence added 2026-11-16, FR-695)
While a machine offers `logins_fill`, they end with (FR-1381): "Latchkey can also sign in to
websites, with any passwords the owner saved in it for you to use: when a page asks for a sign-in,
logins_find lists the saved ones and logins_fill fills one in, without showing you the password."

### Choosing the machine (spec 010 FR-1005, FR-1007)

Named (letter case and surrounding spaces aside): that machine; one that doesn't offer the tool
is answered as if the tool didn't exist there. Not named: the only machine offering the tool, or
the only online one among several; otherwise no guess. Refusals are results with `isError: true`
and no state line:

| Situation | Text returned |
|---|---|
| Several offer it, not one alone online | "Several machines offer shell_run: Sam's MacBook Pro (Mac, online), homeserver (Linux, online). Name one with machine." |
| Unknown name | "No machine is called "pi". Your machines: Sam's MacBook Pro (Mac, online), homeserver (Linux, offline, last seen 2 hours ago)." |
| Named machine lacks the tool | "homeserver doesn't offer notes_find. It's offered by: Sam's MacBook Pro (Mac, online)." |
| No machine offers it | "No machine offers shell_run." |
| Nothing paired | "No machine is connected to this account yet. Open the Latchkey app on your Mac and click Connect, or install Latchkey on a Linux server." |

### The machine's state in every answer (FR-065, spec 010 FR-1009)

Every result from a machine tool, success or the machine's own error, ends with one extra text
block, built by the relay from the state it holds: the answering machine's line and, when the
account has other machines, a second line naming them (decided 2026-10-31):

```
Sam's MacBook Pro (Mac): online · 64% battery, on battery power · keep-awake on · locked · disk 212 GB free of 494 GB · memory 5.1 GB free of 16 GB · load 2.1 on 8 CPUs
Other machines: homeserver (Linux, online)
```

```
homeserver (Linux): online · up 12 days · disk 12 GB free of 100 GB · memory 1.2 GB free of 8 GB · load 0.4 on 4 CPUs
Other machines: Sam's MacBook Pro (Mac, offline, last seen 3 hours ago)
```

The block always starts on a line of its own (FR-200). Claude's apps join a result's text blocks
with nothing between them, so the relay puts one line break at the start of the added block
unless the result's last block that shows something is text already ending in a line break
(empty text blocks are skipped; a result with nothing in it needs none). After an image or any
other non-text block the line break is always added. The machine's own blocks are never changed.

- Mac power: "on battery power", "plugged in", "charging", or "on UPS power".
- Mac keep-awake: "keep-awake on", "keep-awake off", "keep-awake off (battery low)", "keep-awake
  off (too hot)", "keep-awake off (not approved in System Settings)".
- Mac screen, after keep-awake, when the Mac reports it (FR-671): "locked" or "unlocked".
- Mac warnings appended: "battery low: the Mac goes to sleep at 15%" (on battery at 25% or less),
  "the Mac is too hot and may go to sleep" (thermal serious or critical).
- Health (FR-065b), last in the line, on every machine: disk in units of 1,000, memory in units of 1,024. With several
  file systems each is named: "disk / 40 MB free of 20 GB, /var 1.1 TB free of 2 TB". What isn't known is left out.
- Linux uptime: "up 12 days" (two days or more), "up 5 hours" (two hours or more), "up 20 minutes".

When the machine cannot answer, the result is the explanation below instead, which carries the
last known state (and, when offline, the other machines' line).

### Whole files: `files_get`, `files_put` (FR-230 to FR-238)

They use the draft MCP extension `io.modelcontextprotocol/files`, which the relay announces as
`{"upload": {}}` in its capabilities; only `relay/internal/mcpserver/files.go` knows its format.

**Who sees them**: apps whose OAuth client is known and isn't on `claude.ai`. Claude's apps move files only
for connectors added from its directory, so to them the tools don't exist: not in the list, not in
`machines`, and a call is an unknown tool (-32602). An app that sees them and didn't declare `download` or
`upload` for the extension in the request gets the protocol's missing-capability error, and nothing runs.

**`files_get`** (`path`): the text names the file; `_meta` has `downloads` with one entry: `name`,
`mimeType`, `size`, `digest` (`sha-256`, when known), `url`, `credentials: "omit"`, `expiresAt` (1 hour).

**`files_put`** (`file` with `id`, `name`, `mimeType`, `size`, `digest`; `path`; `overwrite`): the app calls
twice. The first call checks the destination and answers with `requestState` and `uploads` (`fileId`, `url`,
`headers`, `credentials`, `expiresAt`: 30 minutes). The app sends the bytes with one `PUT` and calls again with the
same arguments and that `requestState`, within 70 minutes; only then does the file appear, whole. An empty
file takes one call.

**The address** `https://<relay>/files/<token>` needs no other sign-in and works only for that file. `GET`
takes one `Range` (with `If-Range`), so a broken download goes on where it stopped. The answer is always a plain
download (`application/octet-stream`, attachment).

| Status | Meaning |
|---|---|
| 400 | the `PUT`'s length isn't the declared size |
| 404 | the address is unknown, ended, or of the other direction |
| 409 | a file was already sent, or is being sent, to this address |
| 410 | the file changed since `files_get` |
| 416 | the file has no such bytes |
| 422 | what arrived hasn't the declared SHA-256 |
| 429 | eight transfers of the account are running |
| 502, 503, 504 | the machine refused, is offline, or didn't answer in time |

A failure after the first byte cuts the connection, so the app has fewer bytes than announced. Addresses
and running transfers end with the app's access. The relay keeps no byte of a file; its log line has the
size, direction, time and outcome, never the name.

## Long work as a task (FR-1070 to FR-1075)

The relay offers the MCP extension `io.modelcontextprotocol/tasks` in protocol 2026-07-28. A `tools/call` whose
request declares it may be answered with `resultType: "task"`: `taskId`, `status`, `statusMessage`, `createdAt`, `lastUpdatedAt`,
`ttlMs` (null while it runs) and `pollIntervalMs` (2,000 in the first minute, then 10,000). Today that is
`shell_run` and `browser_act` with a script, on a Linux server.

- `tasks/get` gives the same with `resultType: "complete"`, and once `completed` the tool's `result`, with the machine's state as in every
  answer. A command that failed is `completed`, with `isError` in its result. While the machine can't be reached: `working`, with the
  offline text below as `statusMessage` and an interval of 30,000.
- `tasks/cancel` has the machine stop it. `tasks/update` changes nothing, since no task asks for input.
- An id that isn't one of the account's, or is forgotten (a day after its end), is error -32602.

## Results when a machine tool cannot run

All are normal `tools/call` results with `isError: true`, so the AI can explain them to the user.
They are never transport errors or HTTP failures. Since spec 010 they name the machine (until
then: "Your Mac").

| Situation | Text returned |
|---|---|
| Paired, never connected | "Sam's MacBook Pro is offline. It hasn't connected to Latchkey yet." |
| Offline, reason known | "Sam's MacBook Pro is offline. It went to sleep for low battery at 14%, at 2:02 PM (3 hours ago)." |
| Offline, reason unknown | "Sam's MacBook Pro is offline. It was last seen at 2:02 PM (3 hours ago) with 62% battery, on battery power. It didn't give a reason (going to sleep, shutting down or quitting Latchkey). While it's on and has a network, it reconnects by itself, trying at least every 20 seconds." |
| Linux server offline | "homeserver is offline. It shut down at 2:02 PM (3 hours ago)." / "… Latchkey was stopped on it at …" / "… It was last seen at …. It didn't give a reason (shutting down or Latchkey being stopped). While it's on and has a network, it reconnects by itself, trying at least every 45 seconds." |
| Deadline passed | "homeserver didn't answer within 5 seconds. It may be busy or losing its connection." |
| Revoked during call | "homeserver was disconnected from this account while the request was running." |
| Connection lost during call | "homeserver lost its connection while the request was running." |
| Unreadable result | "homeserver sent a result the relay couldn't read." |

Other known Mac offline reasons: too hot ("It went to sleep because it was too hot, at …"), system
sleep ("It went to sleep at …"), shutdown ("It shut down at …"), app quit ("The Latchkey app was
quit at …"). A time on an earlier day adds the date: "at 3:02 PM on Oct 17 (2 days ago)".

Times are rendered in the machine's time zone (reported in state, FR-037) plus a relative time,
for example "at 2:02 PM (3 hours ago)". If the time zone is unknown, UTC is used and labeled.
