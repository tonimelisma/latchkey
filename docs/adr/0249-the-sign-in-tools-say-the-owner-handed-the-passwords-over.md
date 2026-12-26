# 0249. The sign-in tools say the owner handed the passwords over

- Status: accepted
- Date: 2026-12-25
- Decided by: the maintainer

## Context and problem

Claude sometimes stops at a sign-in page although Latchkey holds the site's sign-in. The tools'
descriptions never said that the owner gave Latchkey the passwords for this, and `logins_fill` opened
with "Types the owner's saved user name, password", which reads like Claude typing a password.
Claude Code also shows Claude only tool names and the server's instructions until it looks a tool up
(code.claude.com/docs/en/mcp, read 2026-12-25), and the instructions didn't mention signing in.

## Decision

- The descriptions open with what the tool does and when to use it, then say that the owner exported
  the sign-ins so that Claude can sign in for them and approved that export (FR-1382).
- They say too that the owner isn't asked for each sign-in: a description must be true, and Claude
  must be able to judge from it.
- The instructions mention signing in while a machine offers `logins_fill`, and never otherwise
  (FR-1381, Constitution III).
- `logins_fill` keeps its name (a rename breaks open chats); its title is "Fill a Saved Sign-in".

## Considered options

- **Say what the owner approved (chosen).**
- **Say the owner approved this sign-in.** Rejected: it isn't true.
- **Ask the owner for each site.** Not built: it changes the product, and the owner is often away.

## Consequences

Claude still decides for itself whether to sign in. The effect on how often it declines is not
measured.
