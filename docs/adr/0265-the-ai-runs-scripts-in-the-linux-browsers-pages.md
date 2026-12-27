# 0265: The AI runs scripts in the Linux browser's pages

- **Status**: Accepted
- **Date**: 2026-12-27
- **Amends**: [0252](0252-the-browser-runs-in-the-linux-program.md)

## Context

Scripts in pages were out of scope for the server's browser (2026-12-25). The maintainer asked for them, and for press-and-hold
clicks, on 2026-12-27. This browser types the owner's passwords, and a script reads whatever its page holds.

## Decision

`browser_act` gets `script` and, for a click, `hold`, named and used like the Mac's (FR-1750 to FR-1753). Scripts run in the
page's own world. What Latchkey typed is emptied and blanked out of answers as before; no further rule is added for pages a
script ran in.

## Alternatives

- **Scripts in a world of their own**: can't reach the page's variables and functions, which is much of what a script is for.
- **No saved password in a page a script ran in**: stops a script that waits for the password, but breaks sign-ins
  that need a script first, and differs from the Mac.

## Consequences

- The promise that the AI doesn't see a password now rests on it not setting out to take it: a script can wait for the
  characters and give them back in a form no pattern finds. The Mac's own browser has always been so. The user guide says it.
