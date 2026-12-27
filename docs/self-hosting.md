# Run your own Latchkey relay

The relay is one container with one data volume, at an HTTPS address that your AI can reach.

No technical background? Ask an AI app that can run commands on your Mac to set one up for you on
Google Cloud's free server: it follows [its guide](setup-with-your-ai.md) and asks you only for what
only you can do. Everything that guide chooses (host, address, email, updates) is a setting
described here.

## What you need

- A server that is reachable from the internet, or a tunnel to one (see "HTTPS" below).
- A host name pointing at it: your own domain (`relay.example.com`) or, with no domain, a name
  made from the server's fixed address such as `192-0-2-10.sslip.io`. Passkeys and your AI's
  connector are tied to this name; moving to another later means new passkeys and adding the
  connector again.
- Either an SMTP account for sending email (your email provider, or a service such as Postmark,
  Amazon SES, or Fastmail), or, for a relay that's only yours, a setup code instead (see "A
  relay without an email server").
- Docker or Podman.

## Start it

```sh
docker run -d --name latchkey-relay --restart unless-stopped \
  --read-only --tmpfs /tmp:size=16m --cap-drop ALL --security-opt no-new-privileges \
  -p 443:8080 \
  -v latchkey-data:/data \
  -e PUBLIC_URL=https://relay.example.com \
  -e ACME_EMAIL=you@example.com \
  -e SMTP_HOST=smtp.example.com -e SMTP_PORT=587 \
  -e SMTP_USER=relay@example.com -e SMTP_PASSWORD='…' \
  -e SMTP_FROM='Latchkey <relay@example.com>' \
  -e ALLOWED_EMAILS=you@example.com \
  ghcr.io/tonimelisma/latchkey-relay:latest
```

Then open `https://relay.example.com`, create your account, and continue with "Connect" below.

## Settings

| Variable | Required | Meaning |
|---|---|---|
| `PUBLIC_URL` | yes | The relay's public address, `https://` with no path. Your AI's connector URL is this plus `/mcp`. |
| `SMTP_HOST`, `SMTP_PORT`, `SMTP_FROM` | yes | Outgoing mail server. Port 465 uses TLS directly; other ports require STARTTLS, and the relay refuses to send to a server that doesn't offer it. Only a mail server on the same machine (`localhost`, for testing) may be reached without encryption. |
| `SMTP_USER`, `SMTP_PASSWORD` | no | Set both, or neither if the server needs no login. (With `SMTP_USER` set and `SMTP_PASSWORD` unset, the relay reads the password from an Azure Key Vault at startup: secret `resend-api-key` in the vault `LATCHKEY_KEYVAULT_HOSTS` names, signing in to `AZURE_TENANT_ID` as `AZURE_CLIENT_ID` (`docs/development.md`, "Maintainer setup"); it won't start if one of them is missing. On your own, set both.) |
| `ALLOWED_EMAILS` | no | Comma-separated addresses allowed to sign up. Empty means anyone can sign up; set it to your own address on a personal relay. |
| `ACME_EMAIL` | no | Turns on built-in HTTPS with Let's Encrypt (see below). |
| `TRUSTED_PROXIES` | no | Comma-separated IP addresses and CIDR ranges (for example `172.18.0.0/16`) of reverse proxies whose `X-Forwarded-For` header the relay believes. Set it whenever a proxy sits in front of the relay in Docker: to the Docker bridge gateway for a proxy on the server itself, or to the shared network's range for a proxy in a container (see "HTTPS"). Only connections from the relay's own loopback address are believed without it, and a container never sees the server's proxy as loopback. Empty with a proxy in front means all visitors share one abuse limit. |
| `ALLOWED_CLIENT_HOSTS` | no | Which apps may ask for access to an account, as a comma-separated list of host names. Default: any. See "Which apps can connect". |
| `KEY_FILE` | no | Path of the key file that encrypts the relay's own signing keys. Default `/data/relay.key`. See "The key file". |
| `OPERATOR_NAME`, `OPERATOR_CONTACT` | no | Who runs this relay, and an email address for questions, privacy requests, and security and abuse reports. Set both, or neither. With both, the relay publishes terms of service at `/terms` and a privacy policy at `/privacy`, links them from every page, and tells AI apps where they are. Leave them out on a relay only you use. |
| `OPERATOR_LAW` | no | The law your terms are under, for example `California, USA`. The terms say so only when this is set. |
| `OPERATOR_PROVIDERS` | no | The companies that handle your relay's data for you, in your own words, for example `Example Cloud (hosting) and Example Mail (email delivery)`. Shown in the privacy policy; without it the policy says "the operator's hosting and email providers". |
| `BACKUP_DAYS` | no | How many days you keep backups of the server. The privacy policy mentions backups only when this is set. |
| `SETUP_CODE` | with no email server | At least 12 letters and digits (dashes and spaces ignored). The first account is created by whoever enters it, with no email; then it opens nothing. Makes `SMTP_*` optional. See "A relay without an email server". |
| `REPORTS_INTAKE_URL`, `REPORTS_DEVELOPER_KEY` | no | Where problem reports your users choose to share go, and the public key (base64) they are sealed to. Default: Latchkey's developer. Set both to a fork's developer's intake and key. |
| `REPORTS_BLOCK` | no | `1` stops this relay from forwarding problem reports, on top of each user's own choice; Latchkey then tells your users this relay doesn't forward them. Default `0`. |
| `PORT` | no | Port inside the container, default 8080. |
| `DATA_DIR` | no | Already `/data` in the image. |

Everything the relay stores is in the `/data` volume: one SQLite file, the key file (unless you
moved it, below), plus cached certificates when built-in HTTPS is on. Back up that volume to
back up the relay.

## Which apps can connect

Out of the box any app can ask for access, and none gets it without you signing in and pressing
Allow. Two settings narrow that:

- **Each account, on its account page, under Who can connect**: only the AI services you pick, and IP
  addresses or ranges of your own. The relay then refuses calls from anywhere else. For a service
  whose addresses change it fetches the company's published list, daily, while an account uses it.
  Behind a proxy that isn't on the same machine, set `TRUSTED_PROXIES`, or every call seems to come
  from the proxy.
- **The whole relay, with `ALLOWED_CLIENT_HOSTS`**: only apps that identify themselves from a listed
  host, for example `ALLOWED_CLIENT_HOSTS=apps.example.com,example.org`. Names are exact: no
  `https://`, no port, no wildcards, and a subdomain is a different name. The app must publish a
  client ID metadata document on that host, and every address it sends your browser back to must be on
  a listed host or on your own computer. Apps then can't register themselves with the relay, and the
  relay refuses any other app before contacting its host.

When you narrow the list, apps that no longer fit lose their access at the next start. A value
the relay can't read as a list of host names stops it from starting, with the reason.

## The key file

The relay signs your AI's access tokens with keys of its own. They are stored in the database
encrypted, and the key that opens them is in a separate file, the key file. Someone who gets a
copy of the database without the key file can't forge access.

- The relay makes the file on its first start (32 random bytes, readable only by the relay's
  user) and says so in its log. It never prints the key. Upgrading from a version without a key
  file needs nothing from you: the first start makes the file and encrypts the stored keys, and
  everyone stays signed in.
- By default it is `/data/relay.key`, next to the database. That protects a copy of the database
  file, but not a copy of the whole volume. For more, keep it somewhere else: mount a folder
  that only the relay's user can read (in the container that is user 65532) and point `KEY_FILE`
  at a file in it. The folder must exist; the relay creates the file.

  ```sh
  sudo install -d -m 700 -o 65532 -g 65532 /srv/latchkey-key
  # add to the docker run command:
    -v /srv/latchkey-key:/keys -e KEY_FILE=/keys/relay.key \
  ```

- **Back it up apart from the database.** A backup that holds both is as good as the relay
  itself to whoever reads it.
- The file must stay private: if other users can read it, the relay refuses to start and tells
  you to `chmod 600` it.
- **If the key file is lost or doesn't match**, the relay refuses to start and says so. Put the
  file back from your backup. If you don't have it, delete the stored keys, with the relay
  stopped:

  ```sh
  docker run --rm -v latchkey-data:/data ghcr.io/tonimelisma/latchkey-relay:latest reset-keys --confirm
  ```

  Everyone is signed out and your AI is disconnected: each person signs in again and adds the
  connector's access again. Accounts, passkeys, and paired Macs are kept. The relay never does
  this by itself. The next start makes new keys, and a new key file if there is none.
- Going back to a relay version from before the key file doesn't work on the same database (it
  can't read the encrypted keys). Keep a copy of the database from before the upgrade if you
  want that option, or run `reset-keys` after going back.

## HTTPS

Your AI only connects over HTTPS. Pick one:

- **Built-in (simplest on a bare server).** Set `ACME_EMAIL` and map public port 443 to the
  container's port, as in the example above. The relay gets and renews its own Let's Encrypt
  certificate and keeps it in `/data/certs`.
- **A reverse proxy you already run** (Caddy, Traefik, nginx). Leave `ACME_EMAIL` unset and proxy
  `https://relay.example.com` to the container's port 8080. WebSocket upgrades must pass through
  (Caddy and Traefik do this by default; nginx needs `proxy_http_version 1.1` and the `Upgrade`
  and `Connection` headers). Two things matter for safety: only the proxy may reach the relay's
  port, and the relay must know the proxy's address (`TRUSTED_PROXIES`), or it can't tell
  visitors apart.

  *Proxy installed on the server itself.* Publish the port on the loopback address only, and
  trust the address the proxy's connections arrive from inside the container, which is Docker's
  bridge gateway:

  ```sh
  docker network inspect bridge --format '{{(index .IPAM.Config 0).Gateway}}'   # usually 172.17.0.1
  ```

  In the `docker run` command above, drop `ACME_EMAIL` and replace `-p 443:8080` with:

  ```sh
    -p 127.0.0.1:8080:8080 \
    -e TRUSTED_PROXIES=172.17.0.1 \
  ```

  ```
  relay.example.com {
      reverse_proxy 127.0.0.1:8080 {
          lb_try_duration 60s
      }
  }
  ```

  `lb_try_duration` keeps a request that arrives while the relay restarts (an update) until the
  relay is back, for up to a minute; without it your AI is told "Bad Gateway".

  Never publish the port as `-p 8080:8080` behind a proxy: that opens it on every network
  interface, so visitors can skip the proxy, and on some Docker setups they then arrive from
  that same gateway address and can fake the address the relay limits them by.

  *Proxy in its own container.* Put both on one Docker network and publish no relay port at all
  (no `-p`). Trust that network's address range:

  ```sh
  docker network create proxy
  docker network inspect proxy --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}'   # e.g. 172.18.0.0/16
  ```

  Run the relay with `--network proxy -e TRUSTED_PROXIES=172.18.0.0/16` (your range), and point
  the proxy at the container by name: `reverse_proxy latchkey-relay:8080`, with the same
  `lb_try_duration`. Every container on
  that network is believed, so keep it to the proxy and the sites behind it.

  *If you leave `TRUSTED_PROXIES` empty* in either setup, the relay still works, but it sees
  every visitor as the proxy: all of them share one abuse limit, so one person's failed sign-ins
  or a flood of requests can lock everyone out for a while.
- **A hosting platform** (Fly.io, Render, Google Cloud Run, Railway). The platform provides
  HTTPS; the relay reads the port from `PORT`. Give it a persistent volume at `/data`.
- **A home server without a public address.** Use a tunnel such as Cloudflare Tunnel to
  `127.0.0.1:8080`, with the port published and `TRUSTED_PROXIES` set exactly as for a proxy on
  the server itself (above). The tunnel is for the relay only; your Mac still just dials out.

## Built-in protections

- **Abuse limits.** Sign-in, passkey, pairing, and account requests, client registration, the
  consent page, the token endpoint, and Mac connections are limited per client address; sign-in
  emails are limited per address and for the whole relay; MCP calls are limited per account. The
  limits sit far above normal use. A request over a limit gets `429 Too Many Requests`.
- **Client addresses behind a proxy.** When a request arrives from the relay's own loopback
  address or from an address listed in `TRUSTED_PROXIES`, the relay takes the client's address
  from the last `X-Forwarded-For` entry, the one the proxy added. From any other address the
  header is ignored, even from a private network, so nobody else can fake it. A relay in a
  container sees a proxy on the server as Docker's bridge gateway, not as loopback, so list the
  proxy's address as the relay sees it (the gateway, the proxy's container network, a hosting
  platform's router, a tunnel connector); otherwise every client shares the proxy's address for
  the abuse limits. Make sure your proxy adds that header (the ones above do by default).
- **Headers.** Every response forbids framing, sniffing, referrers, and caching; over HTTPS it
  also sends `Strict-Transport-Security`.
- **Container.** The `docker run` flags above make the filesystem read-only except `/data` and a
  small `/tmp`, and drop all Linux capabilities; the image runs as a non-root user.
- **The server is part of it.** Whoever is root on the relay's server holds its key file and
  database. Give the relay a server or network of its own, open only 80 and 443 to the
  internet, keep SSH behind a VPN or your cloud's tunnel, and turn on automatic security
  updates.

### Example: Docker Compose behind Caddy

A locked-down setup with Caddy in front, both in one compose file. Put the relay's settings
(`PUBLIC_URL`, the SMTP settings, `ALLOWED_EMAILS`, …; no `ACME_EMAIL`, Caddy does HTTPS) in
`relay.env` next to it. The relay believes forwarded addresses only from the compose network's
range, which only Caddy shares.

```yaml
services:
  relay:
    image: ghcr.io/tonimelisma/latchkey-relay:latest
    restart: unless-stopped
    env_file: relay.env
    environment:
      KEY_FILE: /keys/relay.key        # outside the data volume (see "The key file")
      TRUSTED_PROXIES: 172.30.0.0/24   # the network below
    volumes:
      - latchkey-data:/data
      - /srv/latchkey-key:/keys        # add :ro after the first start
    networks: [front]
    read_only: true                    # only /data, /keys and /tmp are writable
    tmpfs:
      - /tmp:size=16m,mode=1777        # SQLite's temporary files
    cap_drop: [ALL]
    security_opt:
      - no-new-privileges:true
    mem_limit: 160m
    pids_limit: 200
    logging:                           # at most 30 MB of container logs
      driver: json-file
      options:
        max-size: 10m
        max-file: "3"
  caddy:
    image: caddy:2-alpine
    restart: unless-stopped
    ports: ["80:80", "443:443"]
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - caddy-data:/data
      - caddy-config:/config
    networks: [front]
    read_only: true
    tmpfs:
      - /tmp:size=16m
    cap_drop: [ALL]
    cap_add: [NET_BIND_SERVICE]
    security_opt:
      - no-new-privileges:true
networks:
  front:
    ipam:
      config:
        - subnet: 172.30.0.0/24
volumes:
  latchkey-data:
  caddy-data:
  caddy-config:
```

The key folder is made once, owned by the relay's user, and must be writable on the first
start: the relay creates the key file itself and refuses to overwrite one that exists. Once the
file is there you may mount the folder read-only (`/srv/latchkey-key:/keys:ro`).

```sh
sudo install -d -m 700 -o 65532 -g 65532 /srv/latchkey-key
```

The `Caddyfile`. Redirects carry one-time codes (the pairing code in `latchkey://paired?code=…`,
OAuth authorization codes), so the access log leaves out the `Location` response header; it
also drops the `Cookie` and `Authorization` request headers, which Caddy redacts by default,
so that stays true if a global option ever turns the redaction off. `lb_try_duration` keeps a
request that arrives while the relay restarts until it is back, instead of "Bad Gateway".

```
relay.example.com {
	log {
		output file /data/latchkey-access.log {
			roll_size 10MiB
			roll_keep_for 720h
		}
		format filter {
			wrap json
			fields {
				resp_headers>Location delete
				request>headers>Cookie delete
				request>headers>Authorization delete
			}
		}
	}
	reverse_proxy relay:8080 {
		lb_try_duration 60s
	}
}
```

## Terms and privacy policy

If other people may sign up on your relay, set `OPERATOR_NAME` and `OPERATOR_CONTACT`. The relay
then shows its own terms of service and privacy policy, filled in with your details; the privacy
policy lists exactly what the relay stores. Read both before you rely on them: they are
plain-language texts that come with the software, not legal advice, and what your country
requires of you may differ. The relay refuses to start if only one of the two is set, or if the
contact isn't an email address.

## For operators: dealing with abuse

The relay's image has no shell, so these are commands of the relay program itself. Run them on
the server while the relay is running:

```sh
docker exec latchkey-relay /relay account list
```

| Command | What it does |
|---|---|
| `account list` | Every account: address, when it was created, last sign-in, whether it is suspended, whether a Mac is connected, and how many AI apps have access. No secrets. |
| `account suspend <email> [reason]` | Signs the account out everywhere, removes your AI's access, disconnects its Mac, and refuses its sign-ins and its Mac until you lift it. Nothing is deleted, and the Mac stays paired. |
| `account unsuspend <email>` | Lifts a suspension. The owner can sign in again and has to approve your AI again. |
| `account delete <email>` | Deletes the account and everything stored about it, like the Delete account button. |
| `account recovery-code <email>` | Prints a one-time code (one hour) its owner enters on "Lost your passkey?" to make a new passkey, for a relay without an email server. |
| `block <email> [reason]` | The address can no longer sign up or sign in. If it has an account, the account is suspended. |
| `unblock <email>` | Removes the block. An account that was suspended with it stays suspended until you run `account unsuspend`. |
| `block list` | The blocked addresses, with when and why. |
| `trace export <email> <reason> [--from YYYY-MM-DD] [--to YYYY-MM-DD]` | Writes the account's full activity (every tool call's content and its events), oldest first, to standard output. The reason is required, and the export is recorded before anything is written. |

- Each command prints one line saying what it did. If it couldn't do it (no such account, not
  an email address), it says why and exits with an error.
- Addresses are matched the way sign-up stores them, so capital letters don't matter.
- A suspended or blocked person who tries to sign in is told so, with your contact address if
  you set `OPERATOR_CONTACT`.
- The running relay follows a command right away for everything new (sign-ins, your AI's
  requests, a Mac connecting). A Mac that is connected at that moment, and your AI's open
  sessions, are closed within about two seconds.
- Every command that changed something, and every trace export, is recorded in the database: who
  ran it, what (for an export, which days), when, and the reason you gave. The record is kept for a year. "Who" is the system user that ran the
  command (`nonroot` in the container); to record a person's name, pass it along:
  `docker exec -e LATCHKEY_OPERATOR=alex latchkey-relay /relay account suspend …`.
- A mistyped command prints the list of commands and does nothing. `relay` with no command
  starts the server, as before.
- The commands read the same settings as the server (`DATA_DIR`, `KEY_FILE`), which
  `docker exec` passes along by itself. They need the key file the server uses (see "The key
  file"); without it they stop and change nothing.

## For operators: when the relay uses too much CPU or memory

Every hour the relay writes a line like this to its log:

```
level=INFO msg="relay stats" cpu_ms=1200 cpu_pct=0 cpu_total_s=95 goroutines=31 heap_bytes=4194304 go_bytes=16777216 machines=2
```

`cpu_ms` and `cpu_pct` are the CPU it used in that hour (`cpu_pct` as a share of one core), so an
idle relay shows a `cpu_pct` near 0. When it doesn't, take a profile of the running relay on its
server; the relay keeps running meanwhile:

```sh
docker exec latchkey-relay /relay profile cpu 30 > cpu.pprof      # 30 seconds of CPU (1 to 300)
docker exec latchkey-relay /relay profile heap > heap.pprof
docker exec latchkey-relay /relay profile goroutines > goroutines.txt
go tool pprof -top cpu.pprof
```

- `go tool pprof` reads the files without the binary; `goroutines.txt` is plain text, every
  goroutine's stack.
- The relay serves profiles only on a socket in its data folder (`diag/profile.sock`), which only
  the relay's own user can open: nothing on its public port, nothing reachable from another
  machine. Run the command as the relay's user (`docker exec` does).
- A profile shows the relay's functions and memory use, never its stored data; it stays where you
  saved it.

## A relay without an email server

For a relay that's only yours, leave out every `SMTP_*` setting and set `SETUP_CODE` instead:

```sh
  -e SETUP_CODE=K7PQ-M2XD-9RTA \
```

- On the relay's page, enter your email address; the next step asks for the setup code instead
  of sending one. After you make your passkey, sign-up is closed: the code opens nothing more,
  and no one else can create an account.
- With an email server as well, the first account still needs the setup code; later ones get
  emailed codes as usual (`ALLOWED_EMAILS` decides who).
- **Lost passkey:** nobody can email you a recovery code, so make one on the server and enter it
  on "Lost your passkey?": `docker exec latchkey-relay /relay account recovery-code you@example.com`.
  It works once, for an hour. As with any recovery, your old passkeys stop working and your AI
  asks you to sign in again; your Mac stays connected.

## Connect

1. **Your AI:** in your AI service's settings, find where it adds a custom connector or MCP server, and
   enter `https://relay.example.com/mcp`. Sign in with your passkey when asked and click Allow. Your
   account page has exact steps for some services.
2. **Mac:** in the Latchkey menu bar app, choose Connect to a Relay…, enter
   `https://relay.example.com`, and confirm in the browser.

## Updating

```sh
docker pull ghcr.io/tonimelisma/latchkey-relay:latest
docker rm -f latchkey-relay
# run the same docker run command again
```

`latest` follows every relay release on main. Each image is signed with cosign, with the key whose public
half is [`relay/image-signing-key.pub`](../relay/image-signing-key.pub), and the signature is in Sigstore's
public log. To check one before you run it:

```sh
curl -fsSLO https://raw.githubusercontent.com/tonimelisma/latchkey/main/relay/image-signing-key.pub
cosign verify --key image-signing-key.pub ghcr.io/tonimelisma/latchkey-relay:latest
```

The database is migrated automatically on start. When a new version changes the database's
layout, the relay first copies it to `/data/backups/relay-<time>-v<version>.db` and keeps the
newest three. To go back to the version before, stop the relay, put that copy in place of
`/data/relay.db`, and start the older image. The first start of a version with the key file
encrypts the relay's stored keys (see "The key file").

### Updating by itself (Podman)

On a server with Podman, a Quadlet unit with `AutoUpdate=registry` keeps the relay on the newest
release: `podman-auto-update.timer` checks daily, restarts the relay with the new image, and goes
back to the previous image if the new one doesn't start. Add `Notify=true`, so the relay tells
Podman when it's ready (it sends `READY=1` once it accepts connections) and a release that
doesn't start is rolled back. [The guide](setup-with-your-ai.md) has a complete unit.
