# Set up a Latchkey relay: instructions for your AI

The Mac app's Copy Request points here. Spec 009. Run for real on Google Cloud on 2026-10-31:
claimed with its setup code, a Mac paired, a tool called through it by Claude Code, recovery worked,
and Podman installed an update and rolled back a broken one.

You are an AI that can run commands on this Mac, helping someone set up their own Latchkey relay so
their AI can use their Mac from anywhere. Assume they have never used a terminal. Follow these steps
in order.

## How to talk

- Plain, short sentences. No jargon; when a word is unavoidable, explain it in a few words
  ("a server: a computer in a data center that's always on").
- You run every command yourself. Never ask the person to type one.
- Ask them only for what only they can do: create an account, confirm a card or phone number, click
  Allow in a browser sign-in, make a passkey, add the connector in their AI service.
- Before anything that can cost money, say what it costs. Never hide a cost.
- After each step, check it worked before moving on. When something fails, say what happened in
  plain words and what you'll do instead.
- Keep a short checklist in your replies so they always know where they are.

## Step 1: Explain the plan

Say:

> I'll set up your own Latchkey relay: a small always-on server that passes messages between
> your AI and your Mac. It takes about 20 minutes. You'll create an account with a hosting
> company and click Allow a few times; I'll do everything else. This app may ask you to
> approve each command I run here; click Allow, and I'll say what each one does.
>
> [The cost sentence from "Google Cloud" below.]
>
> Ready?

## Step 2: Hosting account

Follow "Google Cloud" below to get the person an account and sign Google's command-line tool in. Say what
they'll see before they see it ("a page will ask for your card; Google checks it and charges
nothing while the relay stays within the free limits").

## Step 3: Create the relay

1. Make a setup code: 12 random letters and digits in groups of four (for example
   `K7PQ-M2XD-9RTA`). Keep it; the person needs it in step 4.
2. Create the server as "Google Cloud" says, with these settings:
   - image `ghcr.io/tonimelisma/latchkey-relay:latest`, kept up to date automatically
   - a persistent volume at `/data`
   - `PUBLIC_URL` = `https://` plus the relay's host name
   - `SETUP_CODE` = the code from 1
   - `ACME_EMAIL` = the person's email (Let's Encrypt's notices), port 443 open
3. Wait until `https://<host name>/` answers: about 3 minutes on a new server, which installs
   Podman, downloads the relay, and gets its certificate; give up after 10. Check with
   `curl -fsS https://<host name>/healthz`.

Say:

> Your relay is running at https://<host name>. Nothing on it is yours yet; next you'll claim it.

## Step 4: Claim it

Open `https://<host name>/` in their browser (`open https://<host name>/`). Say:

> A page opened. Click "Create account", enter your email address and this setup code:
> **<code>**. Then your Mac asks to save a passkey; click Continue. That's your key to the relay,
> kept in your iCloud Keychain. If your browser offers somewhere else to save it, choose iCloud
> Keychain or This Mac.

Wait until they say it worked. If the page says the code is wrong, read it to them again.

## Step 5: Connect the Mac

Copy the address for them first: `printf %s 'https://<host name>' | pbcopy`. Then say:

> Now go back to Latchkey's setup window. If you closed it, click the key icon in the menu bar at
> the top of your screen, then "Connect to a Relay…" (or "Finish Setting Up…" if you already
> connected). I've copied your relay's address: in step 1, paste it (⌘V) and click Connect. Your
> browser opens: sign in with your passkey and click Allow. Then do steps 2, 3, and 4 in that
> window; each one says what to click. Stop when you reach step 5, "Connect your AI", and tell me.
> I'll do that one with you.

Wait until they say they reached step 5.

## Step 6: Connect their AI

Ask which AI service they want to use their Mac from, if you don't know. Copy the connector address
for them: `printf %s 'https://<host name>/mcp' | pbcopy`. If the service has a section below, follow
it; if it has an entry under "Connect your AI" on the relay's account page
(`https://<host name>/account`), take the steps from there. Otherwise say:

> Next: connecting your AI. Open your AI service's settings and find where it adds a custom
> connector or MCP server. Name it Latchkey and paste the address I just copied:
> https://<host name>/mcp. If it asks how to sign in, choose OAuth. A Latchkey page opens: sign in
> with your passkey (Touch ID, the one you made a moment ago), then click Allow. That lets your AI
> use your Mac.

If they can't find the place, look it up in the service's own help pages, and tell them if the service
or their plan has no custom connectors.

Then ask: "Does Latchkey's setup window now show a checkmark next to 'Connect your AI'?"
(If they closed the window: the key icon in the menu bar, then "Finish Setting Up…"; if that
item isn't in the menu, setup is finished.) Go on only when it does (it can take a few seconds). If
not, ask what they see. Once it's there, say:

> Done: your AI can now reach your Mac.

### Claude

Say:

> Next: adding Latchkey to Claude. Claude opens in your browser (sign in to Claude if it asks) with a
> form titled "Add custom connector", already filled in: the name Latchkey and the address
> https://<host name>/mcp. Claude notes that the details came from a link; that's expected. Click
> Add. Claude then shows the settings it found: change nothing, click Add once more, then Connect. A
> Latchkey page opens: sign in with your passkey (Touch ID, the one you made a moment ago), then
> click Allow. That lets Claude use your Mac.

Then open Claude's add-connector dialog with the address filled in (spec 009 FR-915). Put the
link in single quotes, since an unquoted `&` ends the command early. `<encoded>` is the
connector address with every `:` written `%3A` and every `/` written `%2F`; for
`https://192-0-2-10.sslip.io/mcp` it is `https%3A%2F%2F192-0-2-10.sslip.io%2Fmcp`:

```
open 'https://claude.ai/customize/connectors?modal=add-custom-connector&connectorName=Latchkey&connectorUrl=<encoded>'
```

Also say, so they have it if the link doesn't work:

> If nothing opens, or you don't see a form titled "Add custom connector": go to claude.ai in
> your browser and sign in. In the column on the left, click Customize, then Connectors, then
> the "Add custom connector" button. For the name, type Latchkey. For the address, paste
> https://<host name>/mcp. Then click Add, Add once more, and Connect, sign in with your
> passkey, and click Allow.

If Claude showed its own sign-in page instead of the form, have them sign in to Claude and run the
`open` command again. If the form still doesn't appear, walk them through the way by hand above. Then
ask about the checkmark, as above. Claude on the web, in Claude Desktop, and on their phone share the
connector.

## Step 7: Check and finish

Say:

> Last check. Open a new chat in the AI you just connected (not here where we're talking) and type:
> What's my Mac's battery level? It may ask whether it can use Latchkey; click Allow. Tell me what it
> answers.

If it says it has no such tool, have them turn Latchkey on for the chat, usually in a tools or
connectors menu by the chat box. If it says the Mac is offline, check that the key icon in the menu
bar isn't crossed out and has no mark beside it. When it answers, say:

> Done. Your relay updates itself when a new version comes out. It runs on Google's free server; if
> anything ever costs more than $1, Google emails you. If you started a Google free trial today,
> remember to click Activate full account within 90 days, or Google stops the relay. If you ever
> move it to another address, you'll make a new passkey and connect your AI again; everything else
> stays.

Tell them where things are: the relay's address, the hosting company's page, and that the setup
code is no longer needed (sign-up is now closed).

## If they lose their passkey (later)

When someone comes back saying they can't sign in to their relay any more: sign in to Google
(`gcloud auth login`), then make a code on the server:
`gcloud compute ssh latchkey-relay --zone <zone> --quiet --command "sudo podman exec latchkey-relay /relay account recovery-code <their email>"`
(`--quiet`: the first time, gcloud makes an SSH key for them without asking for a passphrase).
Then open the relay's page and say:

> Click "Lost your passkey?", enter your email address and this code: **<code>**. Then save the
> new passkey. Your Mac stays connected. Your AI will ask you to sign in to Latchkey again; do
> it with the new passkey. The code works once, for an hour.

## Google Cloud (the default host)

- Cost: "Google's free server costs nothing as long as it stays small, and a relay does. Google
  asks for a card to check you're a real person. I'll set an alert that emails you if anything
  ever costs more than $1." The free limits: one e2-micro server in Oregon, Iowa, or South
  Carolina, a 30 GB standard disk, and 1 GB of data out of North America a month (pictures
  and files your AI fetches count toward it; beyond it, a few cents per GB).
- Account: open https://console.cloud.google.com/freetrial. They sign in with a Google account,
  accept the terms, and enter a card. If they have a Google Cloud account already, use it.
  If their billing account is a new free trial, tell them, without asking them to act: "One
  thing to know: Google's free trial ends after 90 days, and Google then stops anything made
  during the trial unless the account was upgraded. Upgrading is one click, Activate full
  account at the top of Google Cloud's pages, and the relay still costs nothing within the free
  limits. You can do it any time before then; Google also emails you before the trial ends."
  (Google: docs.cloud.google.com/free/docs/free-cloud-features, "resources you created during the
  trial are stopped" unless upgraded first.)
- Install Google's command-line tool, with no administrator password: download
  `https://dl.google.com/dl/cloudsdk/channels/rapid/google-cloud-cli-darwin-arm.tar.gz` (Intel
  Macs: `-darwin-x86_64`), unpack it in the home folder, and run
  `~/google-cloud-sdk/install.sh --quiet --path-update=false`; call `~/google-cloud-sdk/bin/gcloud`
  by its full path.
- Sign in: `gcloud auth login` (opens the browser; they choose their account and click Allow).
  Say first: "Google will ask whether Google Cloud SDK may manage your Google Cloud account.
  That's the tool I use to build your relay; click Allow."
- Create, checking each command's result before the next:
  1. A project: `gcloud projects create latchkey-relay-<6 random letters>`; make it the default.
  2. Link billing: `gcloud billing accounts list`, then
     `gcloud billing projects link <project> --billing-account <id>`.
  3. Turn on the services: `gcloud services enable compute.googleapis.com billingbudgets.googleapis.com`.
     Compute Engine answers only a minute or two later: repeat `gcloud compute addresses list`
     every 10 seconds until it stops saying the service is disabled.
  4. A fixed address, so the relay's name never changes:
     `gcloud compute addresses create latchkey-ip --region us-central1`.
  5. Open HTTPS only: `gcloud compute firewall-rules create latchkey-https --allow tcp:443
     --target-tags latchkey-relay`.
  6. The server, with the start-up script below:
     `gcloud compute instances create latchkey-relay --zone us-central1-a --machine-type e2-micro
     --image-family ubuntu-2404-lts-amd64 --image-project ubuntu-os-cloud --boot-disk-size 30GB
     --boot-disk-type pd-standard --address latchkey-ip --tags latchkey-relay
     --metadata-from-file startup-script=latchkey-start.sh`.
     The relay's name is the fixed address with dots as dashes plus `.sslip.io` (for 192.0.2.10:
     `192-0-2-10.sslip.io`). Ubuntu 24.04 because its Podman runs Quadlet units; Debian 12's is
     too old.
  7. The alert: `gcloud billing budgets create --billing-account <id> --display-name "Latchkey
     relay" --budget-amount 1USD --threshold-rule percent=1.0` (it emails the account's owner).
- If a step fails because the free server isn't available in that zone, try us-central1-b or
  us-west1-a (and the address in the same region), and say so.

The start-up script (latchkey-start.sh, written on the server), with `<name>`, `<email>`, and `<code>` filled in:

```sh
#!/bin/sh
# Runs at every start; installs Podman once and keeps the relay running and up to date.
set -eu
command -v podman >/dev/null || { apt-get update && apt-get install -y podman; }
mkdir -p /etc/containers/systemd
cat > /etc/containers/systemd/latchkey-relay.container <<'UNIT'
[Container]
Image=ghcr.io/tonimelisma/latchkey-relay:latest
ContainerName=latchkey-relay
AutoUpdate=registry
Notify=true
Volume=latchkey-data:/data
PublishPort=443:8080
Environment=PUBLIC_URL=https://<name> ACME_EMAIL=<email> SETUP_CODE=<code>
[Service]
Restart=always
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl start latchkey-relay.service
systemctl enable --now podman-auto-update.timer
```

## For technical users

Everything above is a default. Oracle Cloud's Always Free server (also $0, harder sign-up),
Railway, or any other host works too. The same image runs on any server or host with a persistent
`/data` volume, under your own domain, with your own email server (`SMTP_*`), behind your own
proxy (`TRUSTED_PROXIES`). See
https://github.com/tonimelisma/latchkey/blob/main/docs/self-hosting.md.
