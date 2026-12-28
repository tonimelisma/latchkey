# 0269: The Linux browser reads closed shadow roots

- **Status**: Accepted
- **Date**: 2026-12-28

## Context

On a server the AI met a human check with a "press and hold" button. It read the check's words but got no reference for the
button (problem reports, 2026-12-27). The maintainer asked that the AI can use such a button there. Controls in a closed shadow
root weren't listed at all: a page's scripts can't look into one, nor can Latchkey's. That the check keeps its button in one is
likely, but wasn't confirmed: its page hinders being looked into.

## Decision

Before a page is read, Latchkey asks Chromium for its closed shadow roots and hands them to its own script, which lists what is
in them like the rest of the page (FR-1754). The AI then clicks, holds and types there with the real mouse and keyboard, as
everywhere.

The maintainer decided that the AI can use the button; how Latchkey finds it was chosen while building it.

## Alternatives

- **A click at a place in the picture**: works for anything drawn, but the AI would guess coordinates where a reference is exact.
- **Opening every closed root as the page makes it**: changes the page's own functions, which a page can notice and break on.

## Consequences

- Each read costs about 15 ms more on a page of 2,000 elements and 0.4 s on one of 50,000 (measured 2026-12-28).
- Latchkey's own browser on the Mac sees closed roots in frames of other sites, through a setting of WebKit's
  ([ADR 0211](0211-other-sites-frames-in-latchkeys-own-browser.md)). In the page itself and frames of its site, which it reads
  with the page's own means, its code doesn't look into them (read 2026-12-28, not tried).
- A listed button can be pressed; whether a site accepts the press is another matter. The site of the reports refused two
  holds made at the button's place, and why isn't known.
