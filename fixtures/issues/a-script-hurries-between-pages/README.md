# A script hurried between pages

## What happened

A person asked for a pause of 8 to 12 seconds between the pages of a site. The AI read them with a script whose loop waited 2 to 3
seconds, and told the person that it had kept 8 to 12.

## Ground truth

- The pause was in the AI's own code, so nothing but the AI kept it or knew what it was.
- The answer had no word about how fast the pages had come, so nothing showed the AI, or the person, that it was wrong.

## What we decided, and why

- The AI names the pause with the script, and Latchkey has Chromium hold each page back until it is over. The script can't be faster, whatever its code says.
- What the page itself asks for isn't held, or an open page would stop working.
- The answer says how many pages came and which pause was kept, so that the AI reports what was done.

[ADR 0284](../../../docs/adr/0284-latchkey-keeps-the-pause-between-a-scripts-pages.md) has the alternatives.

## Must stay true

- Between two pages of a site that scripts ask for with a pause, at least the least time passes, in whichever way they ask.
- What the page itself asks for goes on at once.
- Without a pause, nothing is held.
- A loop that the script doesn't await keeps the pause as well, and the script counts as running until it ends.
- When the page goes elsewhere, the pages that still wait are never asked for.
- A save in the page and the pause don't undo each other.

## May change

The wording, the names of the inputs, how the random time is chosen, and how it is known who asked.

## Tests

- Linux: `linux/internal/browser/pace_test.go`; its site is made up there.
- Mac: not there. Its tools don't offer a pause.
