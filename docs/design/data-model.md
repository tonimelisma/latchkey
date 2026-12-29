# Data model (relay, SQLite; the Mac's activity log at the end)

Spec 001.

Everything the relay stores. Anything not listed here is not stored (Constitution VI).
Secrets are stored as SHA-256 hashes unless noted. All timestamps are UTC, stored as Unix
milliseconds. Device public keys are stored as PKIX DER.

| Entity | Fields | Notes |
|---|---|---|
| **users** | id, email, email_verified_at, created_at, deleted_at, wrong_codes, wrong_codes_since, suspended_at, suspended_reason, allowed_origins | Deleting an account hard-deletes all rows below (FR-045), except **operator_log**. `suspended_at` and `suspended_reason` are set by the operator's `account suspend` (FR-196) and cleared by `account unsuspend`. `wrong_codes` counts wrong emailed codes since `wrong_codes_since`; 20 within a day refuse emailed codes for the rest of that day (FR-042a). `allowed_origins` is who can connect (FR-185a): `''` for any, or the picked services (`anthropic`, `openai`) and the Owner's own IP addresses and ranges, apart by commas |
| **passkeys** | id, user_id, credential_id, public_key, sign_count, transports, aaguid, created_at, last_used_at | WebAuthn credentials |
| **email_tokens** | token_hash, user_id, purpose (`verify` or `recover`), expires_at, used_at, attempts | Single use, 15 min; 5 wrong attempts end a code (FR-042) |
| **web_sessions** | id_hash, user_id, created_at, expires_at, reauth_at | Browser session for account pages; `reauth_at` is the last fresh passkey check, for Delete account (FR-048) |
| **devices** | id, user_id, name, kind (`mac` or `linux`), public_key (P-256), takes_logins (approved as a Linux server with the browser on, FR-1722), app_version, os_version, created_at, revoked_at | One row per paired machine; any number per account since spec 010 (migration 13; was one active device per user). Names are unique among an account's active machines, case aside (the code appends " 2", " 3", …); a revoked row keeps its name |
| **device_state** | device_id, online, connected_at, last_seen_at, offline_reason, state_json, tools_json | Latest state only, no history (FR-020). `health` holds free and whole disk and memory, load and CPUs. A Linux server's state adds `uptime_s` and sends the Mac-only fields with fixed neutral values |
| **pairing_codes** | code_hash, user_id, expires_at, used_at | A Mac's pairing: 5 min, single use |
| **device_pairings** | device_code_hash, user_code_hash, name, kind, public_key, takes_logins, created_at, expires_at, polled_at, approved_by, device_id, collected_at | A Linux server's request to be paired (spec 010 plan D7): both codes hashed; 10 min to approve; the device ID is collected once; deleted an hour after expiry |
| ~~oauth_consents~~ | | Dropped 2026-10-25 (migration 6): approvals are not remembered (FR-049a). The account page lists the clients that hold a live access or refresh token in **oauth_requests** |
| **relay_keys** | name, value, format | The relay's own signing keys: the 32-byte HMAC key for OAuth tokens and the CSRF key. Each value is stored encrypted (AES-256-GCM, format 1) under the key in the key file, which is not in the database (FR-186); format 0, the key itself, is what earlier versions wrote and is converted on the first start (FR-188) |
| **oauth_clients** | id, kind (`dcr` or `cimd`), metadata_json, secret_hash, created_at, fetched_at | CIMD documents cached (with their cache expiry), at most the newest 1,000 that no code or token refers to, and deleted a day after their last fetch if none does (FR-095); DCR clients stored, and deleted after 7 days if no code or token for them is live |
| **oauth_requests** | signature, kind (`code`, `pkce`, `access`, `refresh`), request_id, client_id, user_id, requested_at, scopes, granted_scopes, form, session_json, expires_at, used_at, rotated_at, revoked_at | Codes and tokens, keyed by token signature (never raw tokens); written by fosite until 2026-10-27, by the zitadel/oidc storage adapter since, in the same shape. `form` keeps a code's authorize parameters, re-checked at the exchange (redirect URI, PKCE challenge); `session_json` holds subject and expiry times in the shape fosite read (kept so a rollback still reads new rows). `pkce` rows are no longer written (the challenge is in the code's `form`); old ones expire with their code. Codes live 1 min, access tokens 1 h, refresh tokens 90 days |
| **oauth_grants** | request_id, id, user_id, client_id, client_name, client_host, redirect, approved_at, last_used_at | One row per approval on the Allow page (FR-190): the grant's internal request ID (shared by its rows in **oauth_requests**), its public `id` (16 random bytes, what the Mac app and the account page name it by), and what the consent page showed. `last_used_at` is written at most once a minute (FR-192). Deleted with the grant, and by the daily purge once no code or token of the grant is left |
| **client_authorizations** | id, user_id, client_name, at, notified_at | Each time an AI app was given access, so the Owner's Mac is told once; kept 30 days |
| **audit_log** | id, user_id, device_id, at, tool, surface, outcome, duration_ms, call_id, chain, seq, hash | No arguments, no results (FR-022, FR-023); since 2026-11-15 those are in the trace files, never in the database (below). Kept until the account is deleted; nothing is deleted by age (FR-024, FR-630; was 30 days until 2026-10-27). `call_id` is the call's id, unique for all time (FR-632; `''` for entries from before migration 12). Index on (device_id, at) for the Mac's comparison (FR-634). A `revoke_client` from the Mac app is recorded with tool `revoke_client` and surface `Latchkey app`, without the grant's ID and with `call_id` `''`. Each machine's rows form a hash chain (FR-022c, migration 17, ADR 0236): `chain` is the device id (or `user:` and the account's id for a row without one), `seq` the row's place from 1, `hash` SHA-256 over the previous row's hash and the row (`agentproto.AuditHash`). A row is chained when its call ends and never changes after; `seq` NULL means the call is still running, and the relay closes such rows at its next start with the outcome they have: `offline` until the machine is known to have the call, then `error` (FR-022d). Unique index on (chain, seq) |
| **audit_checkpoints** | device_id, relay_seq, relay_hash, agent_seq, agent_hash, agent_at, relay_at | Each machine's last checkpoint after its audit check (FR-634b, migration 18): the relay row it verified and its own log's newest entry (a number and checksum, no content), with both clocks. One row per machine, replaced at each checkpoint; deleted with the machine |
| **report_outbox** | id, user_id, created, sealed, small, tries, next_try | Problem reports the Owner chose to share with Latchkey's developer (spec 014 FR-1413, FR-1414): `sealed` is the report encrypted with HPKE to the developer's public key (`relay/reports`); the relay can't open it; `small` (migration 00016) is the same report without the chat's calls, logs and pages, sealed too, sent instead when an intake refuses the whole one as too large (FR-1451). Deleted once the intake accepts it, when the intake refuses it for good, after 7 days, when the Owner stops sharing (FR-1403), or with the account (cascade). Index on next_try. Replaces `feedback` (spec 001 FR-691 to FR-693, withdrawn; dropped by migration 00015) |
| **report_chats** | user_id, chat, client, first, last, count, trouble, filed | Chats in which something went wrong while the Owner shares problem reports (spec 014 FR-1470): which calls, by tool, time and call id, until the report is filed; then when it was, for 2 hours; a day at most |
| **events** | id, at, kind, user_id, device_id, detail, hour, count, last_at | The relay's event record (FR-631, plan D18): Mac connections and their end, keep-awake changes, sign-in attempts and outcomes, AI apps approved, refused, and removed, changes to who can connect and calls refused by it, pairings and unpairings, machines' audit checkpoints (FR-634c), and refused or failed requests. `detail` is fixed words the relay chooses (outcome, reason, close code, the app's name), never content, codes, tokens, keys, or IP addresses. Refusals and sign-in attempts anyone can cause are counted: one row per hour, kind, account, and detail (`hour` set, `count`, first `at` and `last_at`); `user_id` is NULL without an account, and an unfinished sign-up counts as none. Kept until the account is deleted (cascade); rows without an account are kept too, and grow by at most one per kind and reason an hour |
| **blocked_emails** | email, blocked_at, reason | Addresses the operator blocked (FR-197), normalized as at sign-up; kept until unblocked |
| **operator_log** | id, at, actor, action, email, user_id, device_id, detail | Every operator command that changed something (FR-195) or read an account's content (`trace export`, action `trace-export`, FR-195a, written before the first line is exported, with the days in `detail`): who ran it (the server's user name), what, when, the address it was about, and the reason given. `user_id` and `device_id` let the running relay close that account's connections (FR-198). Not tied to the account, so it survives the account's deletion; purged after one year (FR-199) |

## Outside the database

- The key file (`KEY_FILE`, default `DATA_DIR/relay.key`): 32 random bytes, readable by the relay's
  user only, made on the first start. It encrypts the values in **relay_keys**, and a key derived
  from it seals the trace files (below). It can be kept outside the data volume. A new key file
  (after `relay reset-keys`) can't read the earlier trace lines: readers skip and count them, and
  nothing deletes them.

- **The trace files** (since 2026-11-15; FR-680, FR-681, FR-683 to FR-688;
  `docs/design/contracts/trace-files.md`): each account's full trace in
  `DATA_DIR/traces/<account id>/`, one file a day, `YYYY-MM-DD.trace` (the UTC day a call began),
  folders 0700, files 0600. One line per tool call the relay answered for the account (its own
  `machines` tool and calls that never reached a machine included): the arguments exactly as the AI
  sent them (`machine` included), the whole content the AI got (the status line, images included),
  whether it failed, the outcome, the duration, the call id, the AI app, where the call came from
  (FR-637b), and the machine; and one line per event of the account (**events**; counted ones as
  often as they are logged, the first of each hour). Each line is `{"v":1,"sealed":"<base64>"}`:
  AES-256-GCM under HKDF-SHA256 of the key file's bytes (info `latchkey relay traces v1`), with
  `<account id>/<day>` as authenticated data, so a line can't be moved to another account or day.
  Only ever appended to, each line synchronized to disk before it counts; a line cut short by a
  crash is ended before the next one is written, and readers skip and count lines they can't read.
  Kept until the account is deleted: Delete account (the Owner's, or the operator's
  `account delete`) and the daily purge of unfinished sign-ups remove the account's folder; nothing
  is deleted by age. While the disk holding `traces/` has less than 2 GiB free, nothing is written
  (the operator events `traces_paused` and `traces_resumed`, without an account, mark when) and
  nothing is deleted to make room. Read back only by the operator's `relay trace export <email>` and
  the account's Download full activity (`GET /account/trace`). A backup of the data volume holds
  them like the database.

- With built-in TLS (`ACME_EMAIL` set): TLS certificates and the ACME account key, in
  `DATA_DIR/certs`. Nothing about users.

- Copies of the database made before a version changes its layout (spec 009 plan D4):
  `DATA_DIR/backups/relay-<time>-v<version>.db`, the newest three, holding what the database
  held then (its relay keys still encrypted under the key file). Deleted as newer copies are made.

## Not stored

- Tool arguments or results in the database (they are in the trace files only, FR-023).
- The sign-ins a Mac sends to a Linux server's browser: they pass through memory and are never written
  or logged (FR-1723).
- Passkey private keys or device private keys (they never leave the user's devices).
- IP addresses beyond the HTTP access log, which is deleted after 30 days.

## In memory only

- Abuse-limit counters per client address and per account, pending passkey exchanges, and the
  time each grant's `last_used_at` was last written. Gone on restart.

## On the Mac (the Mac app's activity log, never sent to the relay)

Kept in the Owner's Application Support folder and Keychain, not on the relay, so the relay's
privacy policy doesn't list it (the check below reads only the relay's table above).

| Store | Fields | Notes |
|---|---|---|
| Daily files in `activity/` (since 2026-11-15; FR-680 to FR-682, `docs/design/contracts/trace-files.md`) | `YYYY-MM-DD.entries`: v, seq, id, at (the time's bits), time, kind, call_id, device, key, mac, off, len; `YYYY-MM-DD.content`: the sealed content back to back | The activity log: one line per tool call or removal and per event of the app's own, filed by the UTC day the entry began, only ever appended to, kept until uninstall (FR-026). The sealed content and the fields in the clear are those of the database row below, unchanged, so the chain (FR-612) runs on across the move |
| `SealedActivity` in `activity.store` (SwiftData; until 2026-11-15, kept on disk untouched since, read once to copy it, FR-682) | id, at, sealed, seq, mac, keyID, kind, callID, device | One row per tool call or removal, and since 2026-10-27 per event of the app's own (FR-633), kept until uninstall (FR-026). `sealed` is AES-256-GCM over the entry's JSON (tool, arguments, result, isError, durationMS, with id and time, and since 2026-10-27 the AI app's name, `client`, when the relay sent one, FR-637; an event's category is its tool and its text its result); since 2026-10-26 seq and id are bound to it as authenticated data. `kind` is "action" or "event"; `callID` the relay's call id (FR-632), "" for events and older entries; `device` the device ID of the pairing the call came through, "" when none (all three in the clear for the comparison with the relay's audit, FR-634, and covered by `mac` whenever one isn't its default; added with defaults, so older rows upgraded in place as actions without a call id). `seq` numbers checked entries 1, 2, … (0 = from before the check); `mac` is the chain's HMAC-SHA256; `keyID` is 8 bytes derived from the log key, as hex ("" = not yet labelled, "-" = under a key already gone). Indexes on (at, seq), seq, keyID (FR-203, FR-612, FR-614) |
| Files `<call id>.call` in `Running calls` (since 2026-11-03, FR-667) | sealed mark: call id, start, tool, arguments, device, client, origin | One per call running now, written before it runs and removed once its activity entry is written; AES-256-GCM under the activity log's key, the call id bound as authenticated data. Any left at a start were running when the app stopped without quitting and are recorded then (plan D27). Removed with the data folder at uninstall |
| Files `<task id>.task` in `Tasks` (since 2026-12-29, FR-1079) | sealed: the pairing's device id, tool, state and times of the task, where it saves what it finds (FR-1770), and its result | One per command or page script that outlasted its call; removed a day after its end |
| Keychain `activity-log-key` | 32 bytes | The log key (FR-026a, FR-201) |
| Keychain `activity-log-latest` | version, keyID, seq, mac (57 bytes) | The newest entry Latchkey wrote (FR-613) |
| `safari-window.json` (JSON) | window, lastUse, safari, tab (index, count, address, token), tabs (the addresses of the AI's own window's tabs, to find it after Safari restarts) | The AI's Safari window, or its tab in the Owner's window (spec 005 FR-412), while it is open, so a restarted Latchkey still closes it when unused (spec 005 FR-411); deleted once it closes |

## The privacy policy follows this file

`relay/internal/account/legal_test.go` fails when a table above (or a table in the database) is
not named in the privacy policy's list of stored data (FR-194). Add a table here, and say in
the policy what it holds.
