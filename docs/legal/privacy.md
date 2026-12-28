> **DRAFT, not in effect until the owner approves.** This is a proposal for the hosted relay's
> privacy policy, for the owner to review. Nothing here binds anyone until the owner approves
> it, the placeholders in square brackets are filled, and the relay serves it
> ([ADR 0230](../adr/0230-the-hosted-relays-legal-texts-are-drafts-in-the-repository.md)).
> The reviewer notes at the end are not part of the published text.

# Privacy Policy

Effective [EFFECTIVE DATE]

This policy says what this Latchkey relay knows about you, what it is used for, and how long it
is kept. This relay is run by [OPERATOR LEGAL NAME] ("we", "us"). The policy covers this relay.
You connect it to an AI service that you choose ("your AI service"). That
service, and the Latchkey app on your Mac or Linux server, are mentioned where they matter.

## The short version

- The relay stores what it needs to sign you in, to find your machines, and to show you what
  happened. All of it is listed below.
- The relay keeps the full content of every tool call your AI service makes through it: what
  your AI service asked your machines (your notes, messages, files, screen contents, commands)
  and everything they answered, screenshots and other images included. It is stored encrypted
  with a key we hold, so we can read it. It is kept until you delete your account, and you can
  download all of it from your account page.
- We do not sell your data. There is no advertising, no tracking, and no analytics.
- Delete account, on your account page, removes what the relay stores about you at once, the
  full activity included.

## What the relay stores

**About your account**

- Your email address, when you signed up and when you confirmed the address, and how many wrong
  sign-in codes were entered for it today.
- Who can connect, if you limited it: the AI services you picked and the IP addresses you
  entered.
- Your passkeys' public keys, with what a passkey check needs: an identifier, a use counter, the
  kind of authenticator that made it, and when it was created and last used. The private part of
  a passkey never leaves your devices. There are no passwords.
- A record of each browser you are signed in with: a hashed form of its session cookie, when it
  was created, when it expires, and when you last confirmed with your passkey. That cookie is the
  only one this site sets.
- The codes we email you for sign-up and recovery, in hashed form, for 15 minutes. That a
  recovery code was used is kept for 30 days, so your Mac can tell you about it.
- If we suspended your account: when, and the reason we gave.

**About your machines**

- Each machine's name, whether it is a Mac or a Linux server, the public key it identifies
  itself with, the versions of Latchkey and of its operating system it reported, and when it was
  connected to your account. Its private key never leaves the machine.
- Each machine's last reported state: whether it is connected, when it connected and was last
  seen, and why it went offline if it said so; for a Mac also its battery level, power source,
  whether it is charging and how long the battery should last, how warm it is running, low power
  mode, whether the lid is closed, its time zone, and whether keep-awake is on; for a Linux
  server how long it has been running and its time zone. Only the latest state is kept, not a
  history.
- The list of tools each machine offers to your AI service (their names and descriptions), which
  follows what you turned on with Latchkey on that machine.
- The one-time code that connects your Mac to your account, in hashed form, for 5 minutes.
- The request a Linux server makes to be connected: the name, kind, and public key it sent, the
  codes it showed you (in hashed form), and whether and by whom it was approved, for an hour
  after its 10 minutes run out.

**About your AI service's access**

- Which AI apps you approved: for each approval, the app's name and web address as you saw
  them when you approved it, where the approval was sent, when you gave it, and when it was last
  used.
- The sign-in codes and access tokens issued for those approvals, kept as signatures that can't
  be used to sign in, with their expiry times.
- A description of each AI app that asked to connect: its name and where it sends people
  back to, as the app published or registered it. This describes the app, not you.
- A note of each approval, for 30 days, so that your Mac can notify you of it once.

**About what happened**

- An activity log: for each tool call, an identifier of the call, which tool ran, when, which AI
  app made the call (the name it gave), how long it took, and the outcome (worked, failed, timed
  out, or your machine was offline). It holds no arguments and no results; those are in the full
  activity below. Removing an app's access from your Mac is logged the same way. Your Mac can
  ask for its part of this log, to check it against its own. Each machine's entries are linked
  by checksums, so a change to an earlier entry shows.
- Each machine's last check of that log: the number and checksum of the newest entry it checked,
  the number and checksum of the newest entry in its own log, and both clocks at the time. It
  holds nothing about what the calls did. It is replaced at each check and deleted with the
  machine.
- A record of events on your account, with the time and, where it applies, your machine: each
  time a machine connects and disconnects (and why), each change of keep-awake, each sign-in
  attempt and how it went (passkey, emailed code, or recovery), each AI app you approved,
  refused, or that lost its access, each time a machine was connected to or disconnected from
  your account, and each request the relay refused or failed, with the reason. Refused requests
  are counted per hour rather than one by one. The record never holds what your AI service did
  on your machines, codes, tokens, keys, or network addresses. Requests refused without any
  account are counted per hour in the same way, without anything that identifies who sent them.
- Your full activity: for each tool call your AI service made through the relay, including calls
  that never reached a machine and its questions to the relay about your machines, what your AI
  service sent (the tool and everything it asked for), the whole answer it got back (text,
  screenshots and other images, and the status of your machines that the relay adds), whether it
  failed, how long it took, the call's identifier, which AI app made it, and which machine it
  went to; and the events on your account listed above. It is kept in files of one day each,
  encrypted with the relay's own key. Nothing in it is deleted because of its age. You can
  download all of it from your account page (Download full activity), and we can export it with
  a command on the server.

**Problem reports, only if you turn them on**

Sharing problem reports with Latchkey's developer is off until you turn it on in the Latchkey
app. While it is on, when something your AI service does through Latchkey fails, isn't answered in
time, or has no effect, the relay writes a report of that chat by itself, once the chat is quiet or
after 2 hours, and again if more goes wrong later, without asking you or your AI service first. Your AI service can also write one. Until then the
relay notes which of the chat's calls it was: the tool, the time, the call's identifier, what went
wrong, which AI app it was, and a code for the chat; for a day at most. A report holds:

- what went wrong, in the relay's words or the AI's, and which AI app it was;
- the Latchkey and operating system versions and the screen state (locked or not) of the
  machines involved, or of every machine online at the time when it names none;
- the tool calls of that chat, with what your AI service sent and what it got back; from an AI app
  that doesn't tell the relay which chat a call is of, those of its last 2 hours;
- the relay's own log lines about your account for that time, and each machine's Latchkey log
  and its own record of those calls;
- a record of each web page the chat used in Latchkey's browser: the requests it made and what
  failed; on a Linux server also what got each click and key press, but not which characters were
  typed; on a Mac also what the page showed;
- from an AI app that sends it, its side of the chat: what you asked, and what it answered and did.

Before a report leaves the relay, passwords and codes your AI service handled are blanked out,
and your email address, your machines' names and the relay's address are replaced by labels such
as "machine 1". In what you or your AI service wrote in words, a password or code can only be
recognized by its form, so one can remain there. The report carries no account, email address, machine name, or relay address. It
is encrypted so that only Latchkey's developer, [DEVELOPER NAME], can read it; the relay itself
can't. The relay keeps it, encrypted, only until the developer's service accepts it, at most 7
days. The developer's service then keeps it, still encrypted, until the developer has dealt with
it, and then deletes it. Turning sharing off deletes any report not yet sent.

To build a report, the relay keeps its last 500 log lines about each account, for at most 24
hours, in memory only. They are never written to disk for this, and are gone when the relay
restarts.

**For running the relay**

- The relay's own secret keys, which sign tokens and protect forms, stored encrypted. They are
  not about you.
- A list of blocked email addresses, if we blocked any because of abuse, with when and why.
- A record of what we did to an account (suspending it, lifting a suspension, deleting it,
  blocking its address, exporting its full activity): the email address, what was done (for an
  export, which days), the reason given, who did it, and when. We can't export an account's full
  activity without giving a reason, and every export is recorded. Kept for one year, also when
  the account is gone.
- Counters that limit abuse: how many requests came from a network address, for an account, or
  for an email address in the last minutes. They are held in memory only and are gone when the
  relay restarts.
- The relay's own output, for troubleshooting: the events above, one line each (refused
  requests: the first of each hour), and error messages. They can hold the relay's internal
  identifier of an account or a machine, and never content, codes, tokens, or network
  addresses. We keep it for [LOG RETENTION].
- The web server in front of this relay keeps an access log for 30 days: the network address a
  request came from, the web address requested (which can include your Mac's name when you
  connect it), the time, and technical details of the request such as the kind of browser or
  app. Cookies, tokens, and one-time codes are left out of it.

## What the relay does not store

- Your machines' own activity logs. Each Mac and Linux server keeps its own detailed log,
  including the content of tool calls, on that machine. It is not sent to the relay, except the
  parts of it in a problem report you chose to share.
- Passwords (there are none), the private part of your passkeys, and your machines' private
  keys.
- Your conversations with your AI service. Those are between you and the company that runs it.
  The exception is an AI app that adds its side of a chat to a problem report you chose to share.

## What can be seen in transit

Everything between your AI service, the relay, and your machines travels over encrypted
connections (HTTPS). The relay is where those connections meet, and tool traffic is not
encrypted beyond that. So the server this relay runs on can see tool traffic while it passes
through, and the relay keeps it in your full activity, encrypted with the relay's own key, which
we hold. If that matters for what you let your AI service do, you can run your own relay: the
software is open source.

Your AI service is run by its own company, under that company's own terms and privacy policy, and which one you connect is your choice. On your account page you can limit which AI services and IP addresses may connect; whoever runs this relay can also limit which may ask for access. What you say to it, and what your machines' tools return to it, is handled by that company, not by us. With
each answer from your machine, the relay also tells your AI service the machine's status, such as its
battery level and whether it is online.

## What we use it for

- To sign you in and keep your account safe.
- To connect your AI service to your machines, and to tell it when a machine is offline and why.
- To show you your machines' status, the apps that have access, and the activity log, and to let
  you download your full activity.
- To find and fix what goes wrong and to improve how Latchkey works with your AI service, by
  reviewing what happened in tool calls.
- To email you sign-in and recovery codes, and a notice whenever a machine is connected to your
  account, an app is allowed to use your machines, or your account is recovered. Each notice
  names the network address the request came from; the relay doesn't keep that address.
- To protect this relay from abuse and to keep it running, as our [abuse policy](abuse.md)
  describes.

Nothing else: no advertising, no profiles, no training of AI models.

## Who else handles it

We do not sell your data, and we do not share it for advertising. It is handled only by the
companies we need in order to run this relay: [PROVIDERS]. They process it for us, to host the
relay and to deliver its emails, so your email address and the emails we send you pass through
the email provider. We may also have to disclose what the relay stores when the law requires it.

The server is in [SERVER COUNTRY], which may be a different country from the one you live in.

## How long it is kept

- Your account, passkeys, machine details, and approvals: until you remove them or delete your
  account.
- The activity log, the record of events, and your full activity: until you delete your
  account. Nothing in them is deleted because of its age. If the server's disk runs low, the
  relay stops adding to the full activity until there is room again, and deletes none of it.
- Browser sign-ins: 30 days, or until you sign out.
- Emailed codes: 15 minutes. The code that connects your Mac: 5 minutes. A sign-up that was
  never finished: one day.
- Access tokens: one hour. The tokens that renew them: 90 days from their last renewal. Both are
  removed at once when you remove an app's access.
- The notes of approvals and the web server's access log: 30 days.
- Problem reports: on the relay, until the developer's service accepts them, at most 7 days;
  there, until the developer has dealt with them. The relay's log lines kept for them: 24 hours,
  in memory.
- The relay's own output: [LOG RETENTION].
- The record of what we did to an account: one year. A blocked address: until it is unblocked.

Delete account removes all of this at once and disconnects your machines. Only a blocked address
and our record of what we did stay, if there are any. Copies of the server made for recovery are
kept for [BACKUP DAYS] days, so deleted data can remain in such a backup for up to that long.
Backups are used only to restore the relay after a failure.

## Security

You sign in with a passkey, never a password. Codes, session cookies, and tokens are stored only
as hashes or signatures, never in a form that could be used to sign in. Connections are
encrypted. Your machines only ever connect outward to the relay, and each proves who it is with
a key of its own (on a Mac, kept in its secure hardware). No system is perfectly secure. If we
learn that your data was exposed, we will tell you by email.

## Children

This relay is not for anyone under 18, and we don't knowingly collect data from children.

## Your choices and rights

Your account page shows your machines, the apps that have access, and the activity log, and lets
you download your full activity. There you can remove an app's access, disconnect a machine, and
delete everything with Delete account.

You can also ask us for a copy of what the relay stores about you, to correct it, or to delete
it. Write to [CONTACT EMAIL]. Depending on where you live, the law gives you such rights:
residents of California, of the European Union and the European Economic Area, and of the United
Kingdom, among others, can ask for access to their data, for its correction, and for its
deletion. We will not treat you differently for asking, and we will answer as soon as we
reasonably can and within the time the law sets.

If European or UK data protection law applies to you: we handle your data because it is needed
to provide the service you asked for and to keep it secure, and you can also complain to your
data protection authority.

## Changes

We may change this policy. When we do, we will change the date at the top, and we will tell you
about changes that matter, by email or on this site, before they take effect.

## Contact

Questions, privacy requests, security reports, and reports of abuse: [CONTACT EMAIL].

---

## Reviewer notes (not part of the published text)

### Placeholders

| Placeholder | Where it goes when approved | Notes |
|---|---|---|
| `[OPERATOR LEGAL NAME]` | `OPERATOR_NAME` | As in the terms. |
| `[CONTACT EMAIL]` | `OPERATOR_CONTACT` | One address; also the privacy-request address. |
| `[EFFECTIVE DATE]` | `LegalEffectiveDate` in `relay/internal/account/legal.go` | |
| `[PROVIDERS]` | `OPERATOR_PROVIDERS`, in the owner's words | The hosting and email providers by name. Without it the relay says "the operator's hosting and email providers". |
| `[BACKUP DAYS]` | `BACKUP_DAYS` | How long the server's backups are kept; they hold the database and the trace files ([data-model.md](../design/data-model.md), "The trace files"). Set on the server, not in this repository; without it the policy doesn't mention backups. |
| `[LOG RETENTION]` | new wording in the template | How long the hosted server keeps the relay's output (its container log). Set on the server, not in this repository; the template says nothing about it today. |
| `[SERVER COUNTRY]` | new wording in the template | Where the hosted server is. The template says only that it may be in another country. |
| `[DEVELOPER NAME]` | new wording in the template | Who holds the private key that opens problem reports. On the hosted relay the developer and the operator may be the same person; if so, say "we" here instead, so the policy doesn't suggest a third party. |

### Each data item and what backs it

Every table is in [data-model.md](../design/data-model.md) (Constitution VI,
[ADR 0001](../adr/0001-constitution.md): the relay stores only what that file lists, and
`relay/internal/account/legal_test.go` fails when the served policy misses a table, FR-194).

| Item | Table or store | Backed by |
|---|---|---|
| Email, sign-up, confirmation, wrong codes today, suspension | `users` | FR-042a, FR-045, FR-196 |
| Passkeys | `passkeys` | [ADR 0006](../adr/0006-owner-authentication-passkeys-only-email-recovery.md) |
| Browser sign-ins, 30 days | `web_sessions` | [requirements/sign-in.md](../requirements/sign-in.md) |
| Emailed codes, 15 minutes; a used recovery code, 30 days | `email_tokens` (the purge in `relay/internal/store/signin.go`) | FR-042 |
| Approval notes, 30 days | `client_authorizations` | FR-192 |
| Machines; Linux | `devices` | [ADR 0007](../adr/0007-pairing-browser-sign-in-secure-enclave-device-key.md), spec 010 |
| Latest state only | `device_state` | FR-020 |
| Mac pairing code, 5 minutes | `pairing_codes` | [ADR 0007](../adr/0007-pairing-browser-sign-in-secure-enclave-device-key.md) |
| Linux pairing request, an hour after 10 minutes | `device_pairings` | [requirements/multi-host.md](../requirements/multi-host.md) |
| Approvals; tokens as signatures; 1 hour, 90 days | `oauth_grants`, `oauth_requests` | FR-049a, FR-190, FR-191, [ADR 0013](../adr/0013-apps-with-access-one-row-per-approval-pushed-to-the-mac.md) |
| AI app descriptions | `oauth_clients` | FR-095 |
| Activity log without arguments or results; chained by checksums | `audit_log` | FR-022, FR-023, FR-024, FR-630, FR-022c |
| Each machine's last audit checkpoint: numbers, checksums, clocks | `audit_checkpoints` | FR-634b |
| Event record, counted refusals | `events` | FR-631, [ADR 0017](../adr/0017-relay-audit-trail.md) |
| Full activity: content, encrypted with the relay's key, no age limit, download; operator export | trace files | FR-680, FR-683, FR-684, FR-685, FR-687, FR-688, Constitution VI as amended 2026-11-15 |
| Problem reports: off by default, contents, blanking and labels, sealed to the developer, 7 days on the relay, until dispositioned at the intake | `report_outbox`; the intake | FR-1400 to FR-1403, FR-1412, FR-1413, FR-1414, FR-1424, FR-1441 to FR-1449; [design/feedback-intake.md](../design/feedback-intake.md) |
| Log lines for reports: 500 per account, 24 hours, memory only | the relay's log ring | FR-1442; `relay/internal/reportlog/reportlog.go` |
| Relay keys, encrypted | `relay_keys` | FR-186, FR-188 |
| Blocked addresses; operator's record (exports included, with a required reason), one year | `blocked_emails`, `operator_log` | FR-195, FR-197, FR-199, FR-195a, [ADR 0015](../adr/0015-operator-commands-in-the-relay-binary-the-running-relay.md) |
| Abuse counters in memory | in memory only | [data-model.md](../design/data-model.md), "In memory only" |
| Access log, 30 days, without cookies, tokens, codes | the web server in front of the relay | [self-hosting.md](../self-hosting.md); [ADR 0030](../adr/0030-the-hosted-relays-server-locked-down-and-watched.md) |
| Each machine's own log stays on it | the machines | FR-026, FR-680 |
| Delete account removes it all | | FR-045, FR-687 |
| Disk below 2 GiB: no new trace lines, nothing deleted | | FR-684 |

### Differences from the text the relay serves today

The relay serves `relay/internal/account/templates/privacy.html`. This draft is that text with
these changes, which go into the template (and `LegalEffectiveDate`) when the owner approves:

- Problem reports: no difference. The template's report paragraph was brought up to date ahead
  of this review (FR-1454a, [ADR 0232](../adr/0232-the-served-privacy-policy-describes-problem-reports-as-they-are.md)):
  the chat's tool calls with their arguments and answers, the relay's log lines, each machine's
  log and its record of the calls, on a Mac each page's record (FR-1441 to FR-1449), the
  intake's retention (FR-1424) and the in-memory log ring (FR-1442). Only `[DEVELOPER NAME]` is
  new here.
- The AI service in general terms, none named: no difference; both changed on
  2026-12-26 (FR-194b). `ALLOWED_CLIENT_HOSTS` (FR-180) still decides which may connect.
- That the operator holds the key to the full activity and can export it (FR-685) is said
  plainly, not only "whoever runs the server holds that key".
- The suspension fields in `users` are named.
- Linux servers are named beside the Mac throughout.
- Retention of the relay's own output, the server's country, and backups become explicit
  placeholders rather than optional or silent.

### Decisions only the owner can make

- Whether "to improve how Latchkey works with Claude, by reviewing what happened in tool calls"
  stays: it means the operator may read the full activity of any account, not only when
  something is reported. If it stays, it is the widest use in this policy and belongs in the
  short version too.
- Whether the legal basis for EU and UK users is only "needed to provide the service", given the
  review of tool calls for improvement above (that is closer to legitimate interest).
- `[LOG RETENTION]`, `[BACKUP DAYS]`, `[SERVER COUNTRY]`, `[PROVIDERS]`, and who
  `[DEVELOPER NAME]` is.
