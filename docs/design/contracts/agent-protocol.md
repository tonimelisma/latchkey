# Contract: Mac app ↔ relay agent protocol, v1

Spec 001.

The Mac app ("agent") dials the relay. All messages are JSON objects in WebSocket text frames.
Every message has a `type`. Field names are snake_case. Unknown fields are ignored; unknown types
are an error (close 4005).

## Pairing (before the first connection)

The app pairs once, through the Owner's browser (plan D6):

1. The app opens `ASWebAuthenticationSession` at `https://<relay>/pair?name=<URL-encoded Mac name>`
   with callback scheme `latchkey`.
2. The Owner signs in with a passkey if needed and clicks Connect (or Replace and Connect, when
   another Mac is paired, FR-053).
3. The relay redirects to `latchkey://paired?code=<code>&relay=<relay origin>`. The code is
   single-use and expires in 5 minutes. The app's own sign-in window delivers the link straight
   to the app, which goes on to step 4. A link that reaches the app any other way (opened by the
   system from another browser, while a pairing is in progress or not) is used only after the
   Owner confirms a dialog naming the relay and the email of the code's account, and saying that
   it replaces the current pairing if there is one (FR-054). The link controls the relay, and the
   email is only what that relay answers, so the dialog's title names the relay and its text says
   "<relay> says this is the account <email>"; it also says when the relay differs from the one
   the Mac is paired with (or, unpaired, the one the app suggests). To get the email, the app first asks
   the relay, without using the code:

```http
POST /pair/preview
Content-Type: application/json

{"code": "<code>"}
```

```json
{"email": "owner@example.com"}
```

   Errors are `400` with the same `{"error": …}` as an expired code at `/pair/exchange` (unknown,
   used, or expired code), and `415` without the JSON content type. The endpoint shares the
   pairing endpoints' per-address rate limit. If the lookup fails, or the answer isn't one plain
   email address, the dialog says the link expired and offers no Connect button. If the Owner
   confirms while the sign-in window's pairing is open, that pairing is cancelled and the link's
   code is exchanged instead.
4. The app creates its Secure Enclave P-256 key and calls:

```http
POST /pair/exchange
Content-Type: application/json

{"code": "<code>", "public_key": "<PKIX DER, base64url unpadded>", "name": "Sam's MacBook Pro", "replaces": "dev_old..."}
```

```json
{"device_id": "dev_8f3k..."}
```

Errors are `400` with `{"error": "<sentence for the Owner>"}` (expired or used code, key not
P-256). On success the Mac is added to the account; the account's other machines stay paired
(spec 010 FR-1001; until spec 010 the previous Mac was revoked). `replaces` (optional, spec 010)
is this Mac's own earlier device ID when it pairs again with the same relay: that device is
revoked (closed with 4002) if, and only if, it belongs to the code's account. The name is kept
unique among the account's machines (" 2", " 3", … appended). The app stores the relay URL and
`device_id` in its settings and the key in the Secure Enclave, then connects.

A Linux server pairs without a browser of its own, with a code the Owner types on the relay's
`/link` page (spec 010; `docs/design/contracts/server-program.md`, "Headless pairing").

## Connection

```
GET wss://<relay>/agent/v1
Sec-WebSocket-Protocol: latchkey.v1
```

Limits: max frame 4 MiB. The relay closes connections that exceed it (code 1009).

Message rate (added 2026-10-25, FR-091): after `welcome`, the agent may send 60 messages at once
and then 5 per second on average (a token bucket: 60 tokens, one back every 200 ms). A `result`
or `progress` for a call the relay is still waiting on is not counted, nor is the first `received`
for a call it waits on or stopped waiting on in the last 10 minutes, so answering every
running call at once is always fine. Counted are `state`, `tools`, `goodbye`, and a `result` or
`progress` whose call the relay no longer waits on (timed out or cancelled). A message beyond
the allowance is a protocol violation (close 4005, reason "too many messages"). The app's own
traffic (a `state` every 15 s and on change, `tools` when capabilities change) stays far below
it.

## Handshake

1. relay → agent
```json
{"type": "challenge", "nonce": "<32 random bytes, base64url>", "server_time": "2026-10-19T17:02:11Z"}
```

2. agent → relay, within 10 s
```json
{
  "type": "hello",
  "device_id": "dev_8f3k...",
  "signature": "<base64url ECDSA P-256 signature over UTF-8 'latchkey-agent-v1\n' + nonce + '\n' + device_id>",
  "app_version": "0.1.0",
  "os_version": "26.1",
  "tools": [ /* MCP Tool objects, see below */ ],
  "state": { /* State object */ },
  "features": ["clients"]
}
```

`features` (optional, added 2026-10-25, FR-190) is an array of strings naming the later
additions to this protocol that the app understands. The app sends `["clients"]` when it
understands the `clients` and `revoke_client` messages below, and `"audit"` (2026-10-27) when it
understands `audit_request` and `audit`, and `"feedback"` (2026-11-16) when it understands
`feedback` and `feedback_saved`, and `"report_part"` (2026-11-25, spec 014 FR-1443) when it
answers the relay's `call` of the tool `latchkey_report_part` with its part of a problem report
(arguments and answer: spec 014 contracts/feedback-intake.md). That tool is never in a machine's
tool list: a `hello` or `tools` message offering it is a protocol violation (4005), like the
relay's own tools. `"received"` (2026-12-10, FR-022d) says the agent confirms every call it gets
with `received`. `"logins"` (2026-12-25, FR-1720) says a Mac answers `logins_wanted`, or that a Linux
machine is a Linux server with the browser on, which takes `logins`. `"tasks"`
(2026-12-29, FR-1070) says the machine makes tasks of long work and answers for them ("Tasks"). `"wrap_up"` (2026-12-30, FR-014c) says the machine understands `wrap_up`. Unknown strings are ignored, and
a missing `features` means none. The relay sends `clients` messages ONLY to an agent that listed
`"clients"`: the app up to 0.8.9 treats an unknown message type as a protocol violation.

Signature: ECDSA P-256 with SHA-256 over the UTF-8 bytes of
`"latchkey-agent-v1\n" + nonce + "\n" + device_id`, where `nonce` is the base64url string exactly
as received. Encoded as ASN.1 DER, then base64url without padding (RFC 4648 §5). All base64url
values in this protocol are unpadded.

3. relay → agent
```json
{"type": "welcome", "heartbeat_interval_s": 15, "server_time": "..."}
```
or the relay closes with a code from the table below. To a Linux server a relay that knows `command_finished` adds
`"tells_finished": true` (2026-12-27; fixture `valid/welcome-server.json`): servers and relays update on their own days, and an
older relay would close the connection over the unknown message.

Order of the relay's checks on `hello` (2026-10-25, FR-092): the frame must be JSON with `type`
`hello` (else 4005); then only `device_id` and `signature` are read and verified (else 4001);
only then are the tool list, state, and the other fields parsed and validated (else 4005). So a
hello with a wrong signature is answered 4001 whatever else it contains, and the relay does no
work on a stranger's tool list. Implementation choice: a second, small decode of the same frame
for the two fields (`agentproto.DecodeHelloAuth`) rather than a streaming parser or a separate
authentication message (which would change the wire format).

A device revoked while its handshake is in progress may still receive `welcome`; the relay then
closes with 4002 as soon as the connection is registered (FR-052a).

## State object

Sent in `hello`, in every `state` message, and in `goodbye`.

```json
{
  "battery_percent": 82,
  "power_source": "battery",          // "battery" | "ac" | "ups" | "unknown"
  "charging": false,
  "time_remaining_min": 312,          // null if unknown
  "thermal_state": "nominal",         // "nominal" | "fair" | "serious" | "critical"
  "low_power_mode": false,
  "lid_closed": true,                 // null if unknown
  "time_zone": "America/Los_Angeles", // IANA name; null if unknown
  "keep_awake": "on",                 // "on" | "off_user" | "off_low_battery" | "off_too_hot" | "off_helper_unavailable"
  "observed_at": "2026-10-19T17:02:10Z"
}
```

A machine that offers whole files lists `files_get` and `files_put` in `file_tools`, beside `tools`, in
`hello` and `tools` alike (2026-12-26, FR-232; fixture `valid/tools-files.json`). A relay from before file
transfers ignores the field, so it never shows the AI tools it can't run. Any other tool in it is a
protocol violation (4005; fixture `invalid/tools-files-other.json`); the two lists count as one for the
limits below.

## Agent → relay messages

| type | When | Fields |
|---|---|---|
| `state` | Every `heartbeat_interval_s` and on any change: the first at once, further changes within the same second as one message when the second is over (FR-036a); a change while the connection opened goes once `welcome` has come, if the state differs from the hello's (FR-036b) | `state` |
| `tools` | Enabled capabilities changed | `tools` (full list, replaces the previous one) |
| `received` | The agent has a `call` and its log will show it whatever happens next: sent before the call runs; only with the `received` feature (FR-022d) | `id` (the call's) |
| `progress` | Optional, during a long call | `id`, `progress`, `total` (optional), `message` (optional) |
| `result` | A call finished, or the Owner stopped it by turning its capability off or down (then `is_error` with the reason, FR-066) | `id`, `content` (MCP content array), `structured_content` (optional), `is_error`, `file` (a `files_get`'s, "File transfers"), `trouble` (optional: `nothing_changed`, a click after which the page was the same; the relay counts it for problem reports, spec 014 FR-1470, and never passes it on), `task` (optional, "Tasks") |
| `goodbye` | Before an intentional disconnect | `reason`, `state` |
| `revoke_client` | The Owner removed one app's access in the Mac app (FR-191) | `id` (from the `clients` list) |
| `command_finished` | A command that ran for 5 minutes or longer ended by itself (FR-1037); only from a Linux server whose `welcome` had `tells_finished` | `command` (its first line, at most 200 characters), `seconds`, `exit` |
| `audit_request` | The app compares its log with the relay's audit (FR-634); only with the `audit` feature | `id`, `since`, `limit` |
| `feedback_saved` | The app saved reports from a `feedback` message (FR-693); only with the `feedback` feature | `ids` |

`goodbye.reason`: `low_battery`, `too_hot`, `user_quit`, `system_sleep`, `system_shutdown`,
`user_disconnected`, `updating`.

`updating` (2026-12-30, FR-014d) means that the machine restarts for an update of its own and is back in seconds. It is final
for the connection: the machine still answers the calls it confirmed with `received` before it, and says nothing about a
call that arrives after it. It sends no `received` after it. So the relay gives every call that is unconfirmed at that point
to the machine's next connection, with the same `id`, except a `latchkey_transfer`, which no machine confirms and which
is waited for. A machine that doesn't restart after all answers the calls it has, closes the connection and makes a new one.

`user_disconnected` means the Owner clicked "Disconnect" in the app: the relay revokes the device
(deletes its public key) and closes with 4002. The app deletes its local key.

## Relay → agent messages

| type | When | Fields |
|---|---|---|
| `call` | The AI called a Mac tool | `id`, `tool`, `arguments`, `deadline_ms`, `client` (optional, added 2026-10-27, FR-637: the AI app's name as the relay records it in its audit, e.g. "Claude Code"; empty or missing when unknown), `origin` (optional, added 2026-12-10, FR-637b: what else the relay knows of where the call came from, each part left out when unknown: `caller`, the AI's own words, at most 200 characters; `chat`, 8 hex digits, the same for every call of one chat; `tool_use`, Claude Code's id of the call; `client_version`; `user_agent`; `meta_keys`, at most 16 names), `task` (optional: true when the AI's app takes a task instead of the result; only to a machine with the `tasks` feature) |
| `cancel` | Deadline passed or the AI cancelled | `id`, `reason` (`deadline` or `client_cancelled`) |
| `wrap_up` | The relay is about to restart (FR-014c); only to a machine that announced the `wrap_up` feature and has calls running. The machine answers now each call that only waits for work that goes on | none |
| `notice` | Something the Owner must be told on the Mac | `kind`, `at`, `client` (optional), `machine` and `command` (for `command_finished`) |
| `clients` | Right after `welcome`, and whenever the list changes; only to an agent that announced the `clients` feature (FR-190) | `clients` (full list, replaces the previous one) |
| `audit` | The answer to an `audit_request` (FR-634) | `id`, `entries`, `next_since` |
| `feedback` | Right after `welcome` and whenever the AI files a report, while reports wait; only to a Mac that announced the `feedback` feature (FR-692) | `reports` |

`notice.kind`: `account_recovered` (a recovery link was used, FR-042); `client_authorized` (an
AI app was given access; `client` is its name with the host the relay checked, as on the
consent page, e.g. "Claude (claude.ai)"; added 2026-10-23, host added 2026-10-24).
Sent immediately if the device is online, otherwise right after `welcome` on its next connection;
each `client_authorized` is sent once. `command_finished` (added 2026-12-27, FR-1037; fixture `valid/notice-command.json`): a
long command ended on the server `machine`; `command` holds what the server's `command_finished` said. It goes only to
Macs that are online, and nothing of it is kept. The app shows a macOS notification.

`id` is an opaque string unique for all time (since 2026-10-27, FR-632: `call_` followed by 26
characters of random base32, 128 bits); the relay stores it in its audit and the Mac in its
activity log. Older relays sent ids unique per connection only (`c_1`, `c_2`, …). The agent may
run calls concurrently. A `result` for an unknown or cancelled `id` is ignored.

## Apps with access (`clients`, `revoke_client`; added 2026-10-25, FR-190 to FR-192)

An "app with access" is one approval the Owner gave on the relay's Allow page that still has a
live access or refresh token (a grant). All of Claude's hosted apps share one client ID, so two
entries can name the same client; the unit that is listed and removed is the grant.

relay → agent:

```json
{"type": "clients", "clients": [
  {"id": "grt_k3v9x2m7q4w8z5n1", "name": "Claude", "host": "claude.ai", "redirect": "claude.ai",
   "approved_at": "2026-10-25T16:02:11Z", "last_used_at": "2026-10-25T17:40:00Z"},
  {"id": "grt_p8d2r6t1y7u3s9a4", "name": "Claude Code", "host": "claude.ai", "redirect": "this computer",
   "approved_at": "2026-10-24T09:15:00Z", "last_used_at": null}
]}
```

- The full list every time (it replaces the previous one), sorted newest approval first, at
  most 50 entries.
- `id`: opaque, stable for the grant, 1 to 64 characters of `[A-Za-z0-9_-]`. It is a public
  handle of the grant: not a token, not a token hash usable as a credential, not the client ID.
- `name` and `host` are exactly what the consent page showed, already cleaned: the client's own
  name, and the host the relay checked. A client that gave no name is listed as
  "An unnamed app".
- `redirect` is the host the approval was sent back to, or the literal `"this computer"` for a
  loopback redirect (`localhost`, `127.0.0.1`, `[::1]`).
- `approved_at` and `last_used_at` are RFC 3339 UTC; `last_used_at` is `null` until the grant is
  first used, and is updated at most once a minute (FR-192).
- Sent right after `welcome` (before any notices), and again whenever the list changes: a new
  approval (when its first token is issued), a removal (from the Mac, the account page, a
  recovery, revocation by the client, reuse detection), and when a grant is found expired by
  the relay's periodic purge. A change of `last_used_at` alone does not trigger a send. Account
  deletion and the Mac's own revocation close the connection (4002) instead.

agent → relay:

```json
{"type": "revoke_client", "id": "grt_k3v9x2m7q4w8z5n1"}
```

The relay removes that grant's tokens and codes if, and only if, the grant belongs to this
Mac's account; an `id` of another account, or an unknown one, changes nothing and is not an
error. Either way the relay then sends the new `clients` list (to an agent that announced the
feature). `revoke_client` is counted by the per-connection message allowance, like `state`. The
relay records it in its audit log as metadata only (time, "revoke_client", outcome), never the
`id`.

The app waits 5 seconds after `revoke_client` for a list without the entry and reports a
failure otherwise, so the relay answers at once, also when it removed nothing.

Validity (both sides; fixtures under `fixtures/invalid/`): a `clients` message whose `clients`
is not an array, has more than 50 entries, repeats an `id`, or has an entry with an `id` outside
`[A-Za-z0-9_-]{1,64}`, an empty or missing `name`, `host`, or `redirect`, or an `approved_at`
or `last_used_at` that is not an RFC 3339 time (or `null` for `last_used_at`) is a protocol
violation; so is a `revoke_client` whose `id` is outside that pattern. Times are sent in whole
seconds, UTC, with `Z`, and `last_used_at` is always present (`null` when never used).

Implementation choices (relay): the grant's public `id` is 16 random bytes, generated when the
Owner allows the app and stored beside the grant's internal request ID, rather than derived
from the request ID (which would make every stored ID guessable from one) or from a token
signature. The list is sent under a per-connection lock that covers reading it and writing it,
so two changes can't arrive in the wrong order; a list equal to the last one sent on the
connection (ignoring `last_used_at`) is not sent again, except in answer to `revoke_client`.

## Audit comparison (`audit_request`, `audit`; added 2026-10-27, FR-634)

Only from an agent that listed `"audit"` in `features`. Every relay must know these messages: no
backwards compatibility with older relays (decided 2026-10-27); the relay is deployed before an app
that sends them is installed.

agent → relay:
```json
{"type": "audit_request", "id": "a1", "since": 1793160000000, "limit": 1000}
```
`since`: milliseconds since 1970, inclusive. `limit`: 1 to 1000 (larger is cut to 1000).

relay → agent:
```json
{"type": "audit", "id": "a1", "entries": [
  {"call_id": "call_7Q2M…", "at": 1793160333843, "tool": "shell_run", "outcome": "ok", "duration_ms": 733,
   "seq": 1, "hash": "fd63b3b5…", "surface": "Claude"}
], "next_since": 1793160333844}
```
`seq`, `hash` and `surface` (added 2026-12-08, FR-022c) are the row's place in this machine's
chain, its SHA-256 hash in lower-case hex, and the AI app the hash covers. They are left out
of a row whose call is still running (not yet chained), and `surface` when it is empty. An agent
that doesn't know them ignores them.
Entries are this Mac's (`device_id` of the connection) audit rows with `at >= since`, oldest
first, at most `limit`. `next_since` is the `since` for the next page, or `null` when there are
no more. Rows from before call ids (FR-632) have `call_id` `""`. `outcome` is `ok`, `error`,
`timeout`, or `offline`; `offline` calls never reached the Mac and aren't expected in its log.
The relay writes a call's row before sending it to the Mac, as `offline` with `duration_ms` 0
(FR-022b), makes it `error` when the Mac is known to have the call (FR-022d), and sets the outcome
and duration from the answer. The Mac has it once it sends `received` or an answer; an agent
without the `received` feature is taken to have it once it is sent. So a call the relay never
heard back from (it stopped, lost the connection, or the deadline passed) is `offline` when the
Mac never confirmed it, and `error` or `timeout` when it did, which the Mac's log must then show.
An `offline` call that reached the Mac after all, later than the relay waited, is in its log too
and isn't missing on either side. As with `audit`, no backwards compatibility with older relays:
`received` from an agent that didn't list it closes the connection with 4005, as does any
message a relay doesn't know, so the relay is deployed first.
An `audit_request` with an out-of-range `since` or `limit` is answered with `entries` `[]` and
`next_since` `null`; one whose `since` or `limit` isn't a number, or whose `id` is missing or
longer than 128 bytes, is a malformed message (close 4005). An `audit_request` from an agent that
didn't list `"audit"` closes the connection with 4005. Entries with an empty `call_id` include
the Mac's own audited actions (`revoke_client`) as well as calls from before call ids; the
comparison leaves them all out and counts them.

Comparison on the Mac: over the same period, every relay entry with a `call_id` and an outcome
other than `offline` must have a log entry with that call id, and every log entry with a call id
must be among the relay's entries. A call still running (no relay entry yet, at most its
deadline old) is not counted as missing. A relay call missing from the Mac that is older than
the Mac's first logged call with an id (for this pairing) was made before the Mac's app could
store ids, and is counted with the calls from before call ids; with no id'd call in the Mac's
log, nothing is left out that way (2026-10-27). That point is never later than the switch-over
itself, 2026-10-28 05:38:15 UTC (app 0.8.24's first connection), so a wiped and refilled log
can't excuse later calls.

The Owner can accept the differences a comparison reported (FR-638, ADR 0235): the Mac appends an
audit event to its own chained log naming the accepted call ids by kind (missing, or twice) and
side. Later comparisons leave out a difference of the kind and side its id was accepted for and
count it as accepted earlier (FR-639); an id accepted as missing on one side that turns up there
matches as usual. Nothing about this crosses the protocol: the relay's audit is unchanged.

A relay call missing from the Mac (outcome `error` or `timeout`) during which the Mac's own log
shows an app from before spec 001 FR-666 beginning to quit (its app event "Quitting", from 5 s
before the call's `at` to 5 s after `at + duration_ms`) was cut off by that quit: it is named
apart and doesn't count as missing (FR-668, 2026-11-03). Calls cut off by later quits or crashes
are in the Mac's log (FR-666, FR-667) and are matched like any other.

### Audit chain (added 2026-12-08, FR-022c)

Each machine's rows are chained in the order their calls end. A row's `hash` is SHA-256 over
these fields, each written as an 8-byte big-endian length followed by its bytes:

1. the label `latchkey audit chain v1`;
2. the previous row's hash (32 zero bytes for `seq` 1);
3. `seq`, `call_id`, `at`, `tool`, `surface`, `outcome` and `duration_ms`. Numbers are in
   decimal; a missing `surface` is the empty string.

`agentproto.AuditHash` is the reference, and `TestAuditHashVector` holds a fixed vector
(fixture `valid/audit-chained.json`'s first row is its first row). Once chained, a row never
changes.

### Sign-ins for a Linux server's browser (`logins_wanted`, `logins`; added 2026-12-25, FR-1720 to FR-1724)

Both only with the `logins` feature. The relay sends a Mac `{"type": "logins_wanted"}` when a Linux
server of the same account with the browser on is online: at whichever of the two connects second. The Mac answers, and
from then on also after each export or removal on that connection:

```json
{"type": "logins", "at": "2026-12-25T10:00:00Z",
 "logins": [{"title": "Example", "site": "example.com", "user": "sam", "password": "…", "otp": "otpauth://…"}]}
```

`at` is when the owner handed them over or removed them; an empty list means removed; `otp` is left out when
there is none. The relay sends the same message to every online server of the account with the browser on and keeps
nothing; it logs the count. A server keeps the list with the later `at`. `logins` from anything but a Mac
with the feature, a list that is missing, no `at`, or a sign-in without a site closes the connection
with 4005; the reason never quotes the message.

### Checkpoints (`audit_checkpoint`, `audit_checkpoint_saved`; added 2026-12-08, FR-634b, FR-634c)

Only from an agent that listed both `"audit"` and `"audit_checkpoint"` in `features`; from any
other agent `audit_checkpoint` closes the connection with 4005. As with `audit`, no backwards
compatibility with older relays: the relay is deployed before an agent that sends it.

agent → relay, after an audit check:
```json
{"type": "audit_checkpoint", "id": "k1", "relay_seq": 1, "relay_hash": "fd63b3b5…",
 "agent_seq": 41, "agent_hash": "abab…", "agent_time": 1793160300000}
```
- `relay_seq` and `relay_hash` name the newest chained relay row the agent verified. They are
  `0` and `""` while the relay has none for it.
- `agent_seq` and `agent_hash` are the agent's own log's newest entry and its checksum, at most
  64 bytes, in lower-case hex. They are `0` and `""` for an empty log.
- `agent_time` is the agent's clock, in milliseconds since 1970.

A hash that isn't lower-case hex of the right length, or a hash without its number (or a number
without its hash), is a malformed message (4005).

relay → agent:
```json
{"type": "audit_checkpoint_saved", "id": "k1", "saved": true, "relay_time": 1793160300120}
```
`saved` is false, and nothing changes, when the relay row it names isn't in this machine's chain
with that hash. The relay records each checkpoint as an `audit_checkpoint` event (FR-631): saved
or refused, the row and entry named, a clock difference over a minute, and an `agent_seq` lower
than the last saved one's.

Every `audit` page to such an agent carries `witness`, the last checkpoint the relay kept (absent
before the first):
```json
"witness": {"relay_seq": 1, "relay_hash": "fd63b3b5…", "agent_seq": 41, "agent_hash": "abab…",
            "agent_time": 1793160300000, "relay_time": 1793160300120}
```
The agent keeps its own record of each saved checkpoint: the relay row, its hash and
`relay_time`. It never takes the relay's `witness` as its record. At the next check it:

- asks for pages from at least 10 minutes before that `relay_time`, so the rows chained after
  the checkpoint are in them (a call lasts at most 200 seconds);
- checks the rows with `agentproto.VerifyAuditChain`'s rules (FR-634d):
  - rows after the checkpoint follow on from it one by one, each with the right hash;
  - the checkpoint's own row, if in a page, has the same hash;
  - no row numbered at or before it started after `relay_time`, which would mean the relay's
    chain went back;
  - no row is listed twice;
- compares the `witness` with its record, and the `witness`'s `agent_seq` and `agent_hash` with
  its own log.

A break is the check's result, and no checkpoint is sent past it. An agent with no record yet
(its first check after updating) takes the first chained row in the pages as given and checks
the rest from it. An agent sends a checkpoint only after a check where every call matched (or
every difference was accepted), since the next check starts near it.

Each side then holds the other's last head: the agent's log records the relay row it verified,
and the relay keeps the agent's newest entry. Neither can rewrite what came before without the
other noticing at the next check.

## The AI's feedback reports (`feedback`, `feedback_saved`; added 2026-11-16, FR-690 to FR-695)

relay → Mac:

```json
{"type": "feedback", "reports": [
  {"id": "fb_7Q2MXK4RZB3N8P5TVWYC6DHJ9F", "at": "2026-11-16T21:30:00Z", "client": "Claude Code",
   "machine": "Sam's MacBook", "summary": "Create filter ignored three clicks", "details": "…"}
]}
```

Mac → relay, once the files are written: `{"type": "feedback_saved", "ids": ["fb_…"]}`.

The relay sends every report of the account no Mac has saved yet (at most 50 a message, oldest
first) right after `welcome` and whenever the AI files one; a report may come more than once
until it is saved, and the Mac writes each id once. Only Macs that announced `"feedback"` get
them (a Linux server never does). Ids are `fb_` and 26 characters of the call id alphabet.
Limits (both sides; fixtures `valid/feedback*.json`, `invalid/feedback-*.json`): summary 1 to
500 characters, details up to 20,000, client and machine up to 200, `at` required, at most 50
reports or ids. A `feedback_saved` from an agent without the feature closes with 4005.

## File transfers

Added 2026-12-26 (FR-230 to FR-238, [ADR 0255](../../adr/0255-whole-files-move-over-https-beside-the-connection.md)).
The WebSocket carries only what is to be moved; the bytes go through an HTTPS request the machine makes to
the relay, so they delay no other message. Go: `relay/agentproto/transfer.go`.

**`files_get`** is an ordinary call. Its `result` adds `file` (fixture `valid/result-file.json`): `path` (the
full path), `name`, `mime_type`, `size`, `modified_at`, `version` (the machine's own mark of this state of
the file, which any change to it changes) and `sha256` (base64url without padding; left out when hashing
would take too long).

**`files_put`** reaches the machine with `put` beside `arguments` (fixture `valid/call-put.json`), which
only the relay sets: `{"stage": "check"}` asks whether the file may be written there, before any byte;
`{"stage": "finish", "upload": "<id>"}` gives the staged file its name. Without `upload` the file is empty.

**The bytes**: the relay sends a `call` of `latchkey_transfer`, a name no machine may list (fixture
`left-out/tools-transfer-name.json`). Its arguments:

| Field | Meaning |
|---|---|
| `transfer`, `token` | the transfer's id and a token for this one request |
| `direction` | `send` or `receive`, as the machine sees it |
| `path`, `version`, `offset`, `length` | `send`: that many bytes from there, if the file still is that version |
| `upload`, `size`, `sha256` | `receive`: the file to stage, checked against both |

The machine dials within 25 seconds, with `Authorization: Bearer <token>`, and follows no redirect:

- `send`: `POST /agent/v1/transfers/{transfer}` with exactly `length` bytes. It checks what Files may read
  again, and that the file is still that version, before the first byte and before the last ones. A
  `length` of 0 only asks for the checks: no request follows.
- `receive`: `GET` of the same address, whose answer has `size` bytes. They go to a file in Latchkey's own
  folder; it stays only when size and SHA-256 are right, for 75 minutes at most, and none outlives a restart.

The machine then answers the call. A refusal may carry a code in `structured_content`:
`{"code": "changed"}` (another version) or `{"code": "mismatch"}` (wrong size or SHA-256). `cancel` stops a
transfer like any call, and so does the owner turning Files down or pausing. A transfer takes at most 30
minutes, a pause in it 30 seconds, a file 2 GiB. The machine's log has the file's name and size, never its
content, folder, address or token.

## Tools

Tool objects follow the MCP `Tool` shape (`name`, `title`, `description`, `inputSchema`,
`outputSchema`, `annotations`), plus one extension in `_meta`:

```json
{"_meta": {"latchkey/deadline_ms": 5000}}
```

`inputSchema` is required and must be a JSON Schema object with `"type": "object"`; `outputSchema`,
if present, likewise. Names use only letters, digits, `_`, `-`, and `.`, 1 to 128 characters (MCP
tool name rules). Anything else the relay's MCP SDK refuses breaks the rules too; today that is an
`x-mcp-header` annotation that isn't a non-empty HTTP token on a `string`, `integer`, or `boolean`
property, or repeats another (case-insensitive, at any depth).

The relay leaves out a tool that breaks one of these rules, or one below on names and properties, and keeps the
others and the connection (FR-091a, [ADR 0262](../../adr/0262-the-relay-leaves-out-a-tool-that-breaks-a-rule.md);
fixtures `left-out/`). Of two tools with one name the first stays. The relay's log names each tool it left out and
why; the machine isn't told. A message that can't be read, or a list over the limits, still closes the
connection (4005).

Implementation choice (security scan, 2026-10-24): the relay checks the SDK's rules by trying
each tool on a throwaway SDK server and treating its panic as a refusal, rather than copying the
rules (which would drift when the SDK is updated) or only recovering at registration (which would
store a list the relay can't serve). Registration also recovers, as a second line, and leaves a
refused tool out.

The relay caps `deadline_ms` at 60000 (a declared deadline below 1 ms counts as 1 ms; one that
is not a positive number as the default). Tool names must not collide with relay tools
(`laptop_status`, and since spec 010 `machines`) or `latchkey_transfer` (fixture `left-out/tools-machines-name.json`). No tool may define a top-level input
property `machine` or `caller`: the relay adds both to every tool, to name the machine (spec 010) and to
say who is calling (FR-637a), and takes them out of a call's arguments before forwarding (fixtures
`left-out/tools-machine-property.json`, `left-out/tools-caller-property.json`). A machine reads
who called in the call's `origin`.

## Several machines (spec 010)

`hello` may carry `kind` (`"mac"`, the default when missing, or `"linux"`) and `name` (the name
the machine asks to be shown by; cleaned, at most 100 characters). Another `kind` is a protocol
violation (close 4005, fixture `invalid/hello-bad-kind.json`); a `kind` other than the one the
device was paired as closes the connection with 4005 ("machine kind doesn't match the pairing").
With a `name`, the relay renames the device, unique among the account's machines without regard
to Unicode letter case (" 2", " 3", … appended), and `welcome` carries the name it kept:

```json
{"type": "welcome", "heartbeat_interval_s": 15, "server_time": "...", "name": "homeserver 2"}
```

A Mac's state adds `screen_locked` (true or false, optional: left out when not known; FR-671).
A Mac with no battery (a desktop or a virtual Mac) adds `has_battery: false`, and its
`battery_percent` means nothing then; a Mac with a battery leaves it out (FR-065a; fixture
`valid/state-no-battery.json`).
A Mac's state also adds `share_reports` (true or false, optional): the Owner's choice to share
problem reports with Latchkey's developer (spec 014 FR-1400, FR-1403); the relay offers the
`feedback` tool only while a machine of the account sends true. The welcome adds
`reports_blocked: true` when the relay's operator blocks forwarding them (spec 014 FR-1415a). The
`feedback` and `feedback_saved` messages (spec 001 FR-692, FR-693) are withdrawn: the Mac no longer
announces the `feedback` feature, and the relay sends no reports to a Mac.
The Mac reads it as it is for every state it sends, the heartbeat's too, and sends a state at
once when macOS says the screen was locked or unlocked.

Every machine's state may have `health` (2026-12-27, FR-065b; fixtures `valid/state-health.json`,
`valid/state-linux.json`): `disks` (a list of `path`, `free_bytes`, `total_bytes`), `memory_free_bytes`,
`memory_total_bytes`, `load` (the last minute's average) and `cpus`, each left out when unknown. It always
changes, so a change of it alone sends no `state`; it goes with the heartbeat's.

A Linux server's state adds `uptime_s` (seconds, optional) and sends the Mac-only fields with
fixed values the relay ignores for it: `battery_percent` 0, `power_source` "unknown", `charging`
and `low_power_mode` false, `time_remaining_min` and `lid_closed` null, `thermal_state` "nominal",
`keep_awake` "on" (fixtures `valid/hello-linux.json`, `valid/state-linux.json`,
`valid/welcome-name.json`). A Linux server announces the `audit`, `audit_checkpoint`, `report_part`, `received` and `wrap_up` features, and `logins` too when its browser is on (its
log has no chain of its own, so its checkpoints carry `agent_seq` 0 and `agent_hash` `""`; it
records each saved checkpoint as an audit event with a `checkpoint` field and sends one only after
a check where every call matched); `clients` and
`notice` go only to Macs, and a `revoke_client` from a machine that isn't a Mac, or a `command_finished` from a Mac, closes it with 4005.
Its `goodbye` reasons are `user_quit` (the service stopped), `system_shutdown`, `updating`, and
`user_disconnected` (uninstall).

A tool list (in `hello` or `tools`) holds at most 256 tools and at most 512 KiB of JSON (the
`tools` value as sent); a larger one is a protocol violation (close 4005; added 2026-10-25,
FR-091). The app's full list today is 15 tools and a few tens of KiB. A `tools` message that
repeats the current list changes nothing: the relay neither stores it again nor tells the AI the
list changed.

## Tasks (2026-12-29, FR-1070 to FR-1075, [ADR 0280](../../adr/0280-long-work-is-an-mcp-task.md))

A `call` with `task: true` whose work goes on may be answered with a `task` beside the plain `content`: `id` (the machine's own),
`status` (`working`, `completed`, `cancelled`), `message` (how it stands, for the AI or the person), `created_at`,
`updated_at`, and once it ended `kept_until`. The machine keeps it before it answers.

The relay asks about one with a `call` of `latchkey_task_get`, and stops one with `latchkey_task_cancel`, both with the
arguments `{"task": "<id>"}`. No machine may list these names. The answer has the `task`, and for a completed one the work's `content` and `is_error`.
An answer without a `task` means that the machine doesn't know it. These calls are in no log of the AI's calls,
and the machine sends no `received` for them.

## Liveness

- The relay marks the agent offline if it receives no frame for `2 × heartbeat_interval_s + 5`
  seconds (35 s by default).
- The relay also sends WebSocket ping frames every 15 s; the agent's WebSocket library answers them.

## Close codes

| Code | Meaning | Agent should |
|---|---|---|
| 1000 | Normal | Reconnect with backoff unless quitting |
| 4001, any reason but "account suspended" | Authentication failed (reason "authentication failed") | Show "Sign in again"; keep the local key and pairing; try again every 5 minutes, and at once on wake or a network change (FR-206). A Linux server deletes the sign-ins it holds (FR-1724) |
| 4001, reason "account suspended" | The account is suspended by the relay's operator (FR-196) | Show "This account is suspended on the relay" and to contact the relay's operator, never "Sign in again"; keep the local key and pairing; try again every 5 minutes, and at once on wake or a network change (FR-204) |
| 4002 | Device revoked | Delete the local key; show "Disconnected from account" |
| 4003 | Replaced by a newer connection for this device | Show "Replaced"; try again after 30 s (FR-206; only one copy of the app runs, FR-207) |
| 4004 | Protocol version not supported | Show "Update required"; try again every 5 minutes (FR-206) |
| 4005 | Protocol violation (malformed or unknown message, oversized tool list, too many messages) | Reconnect with backoff; report a bug |
| 4006 | Handshake timeout | Reconnect with backoff |

Suspension (2026-10-25, FR-196): when the relay's operator suspends an account, the relay
closes the Mac's connection with 4001 and answers every new connection of that Mac with 4001
while the suspension lasts. It uses 4001 and never 4002 for this, because the app deletes its
key on 4002: a suspension must not make the Mac forget its pairing. The device and its key stay
stored on the relay, so the same pairing connects again once the suspension is lifted. The
close reason is the text "account suspended" (an ordinary failed authentication has
"authentication failed").

The agent tells the two apart by that reason, compared exactly; a 4001 with any other reason,
or none, is a failed authentication. While suspended it tries again every 5 minutes (no
backoff, no jitter: one Mac per account), and at once on wake or a network change, the triggers
of its normal reconnect (FR-204). Each attempt is refused in the handshake, after the signature
is verified and before anything is registered: one short connection and one database read. The
relay's per-address limit on `/agent/v1` (30 at once, then one every 2 seconds) is not reached
even by a Mac whose network changes every 10 seconds
(`TestASuspendedMacRetryingNeverReachesTheConnectionLimit`).
