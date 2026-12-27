# 0261. The owner limits which AI services can connect, by address

- Status: accepted
- Date: 2026-12-26
- Deciders: maintainer
- Supersedes the default in [0005](0005-oauth-authorization-server-zitadel-oidc-plus-claudes-client.md) (D4) that a relay accepts only Claude's apps

## Context and problem

A relay is an MCP server, and the maintainer wants it "usable in any AI service the user chooses". Until
now it took only apps that identified themselves from `claude.ai`, unless its operator changed that. The
maintainer decided to "change it to limit connections to specific providers as a setting", where "you can
choose from templates, or create custom IP addresses/ranges" (2026-12-26).

Anthropic publishes two fixed ranges and says they cover tool calls to MCP servers; OpenAI publishes a file
of about 400 ranges for ChatGPT's connectors, says it changes, and asks to fetch it regularly. No such list
was found for Mistral, xAI, Perplexity or Google's Gemini; Microsoft publishes tags, not ranges.

## Decision

- Every account starts with any AI service: one still needs the Owner to sign in and press Allow.
- On the account page the Owner can choose "Only these": templates for Anthropic and OpenAI, and up to 100
  addresses or ranges of their own (FR-185a). The relay checks the address of every `/mcp` request (FR-185b).
- A template follows what its company publishes. OpenAI's file is fetched daily while an account uses it, with
  a copy built in for the first start; a fetched list that is empty or lists a range wider than a /12 (IPv6: a
  /28) is not used (FR-185c). Anthropic publishes no file, so its ranges are in the code.
- `ALLOWED_CLIENT_HOSTS` stays for an operator who wants to limit the whole relay. Unset, it allows any host.

## Consequences

- Good: any AI service that speaks MCP can be used, and a stolen token is useless from elsewhere once limited.
- Good: self-hosting needs no setting for another service.
- Bad: any app can ask, and self-registration is on by default; it is limited per address, and unused
  registrations are deleted after 7 days.
- Bad: a company's addresses are shared by everyone who uses it, so the limit names the company, not the person.
- Bad: when a company starts calling from an address it hasn't published, its calls are refused; the Owner's
  activity shows that.

## Alternatives considered

- Checking the app's name or host instead of its address: names itself, so it says nothing about a stolen
  token.
- The operator's list alone: an Owner on someone else's relay could not use it.
- Refusing at `/token` too: a token gives nothing without `/mcp`, and one check is one place to be right.
- Blocking the machine-side address: every machine only dials out to the relay.
