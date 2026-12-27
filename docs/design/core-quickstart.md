# Quickstart: from a fresh Mac and a new account with an AI service

Spec 001.

The setup checklist for SC-01 (under 5 minutes, under 10 actions, no router or Terminal steps).
Each numbered step is one action by the Owner. The relay address is shown as
`https://relay.example.com`.

## On the Mac

1. Open Latchkey (downloaded from the project's releases). A key appears in the menu bar.
2. macOS says a background item was added: click it, and turn on Latchkey in System Settings →
   General → Login Items (once; this is the keep-awake helper, FR-073).
3. In the menu, choose **Connect to a Relay…**, enter `https://relay.example.com`, and press
   Connect. The browser opens.
4. Choose **Create an account**, enter your email, and press Continue.
5. Open the link in the email and press **Create passkey** (Touch ID).
6. Press **Connect**. The menu now says Connected.

## In your AI

7. In your AI service's settings, find where it adds a custom connector or MCP server, name it
   Latchkey, paste `https://relay.example.com/mcp`, and add it. If the service then shows the settings
   it detected, leave them as they are and go on; the relay can't skip that screen.
8. Sign in with your passkey and press **Allow**.

## Try it

9. In your AI on your phone, ask "What's my laptop's battery?". Where the connector
   belongs to your account with the service, it is already there (US1).

That is 9 actions. Creating the account during step 4 means your AI's own sign-in (step 8) needs
only the passkey, with no email round trip inside your AI's sign-in window.

## What to expect when the Mac is away

- Mac asleep or shut down: your AI answers right away with "Your Mac is offline…" and the reason
  when known (US2).
- Ask your AI "Is my laptop online?" to get `laptop_status` at any time.
