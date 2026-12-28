# Keys sent as a list were refused

## What happened

The AI sent the keys to press as a list, `["Enter"]`, to a server. It was refused with "keys must be text".

## Ground truth

- The Mac takes a list. The relay shows an AI with a Mac and a server one tool for both, with the Mac's list in it.
- AI apps also send one text with spaces between the keys, `"Tab Tab"`, because the description gives such examples.

## What we decided, and why

A server takes a list and one text. The AI sees one tool for both machines, and that tool already said a list.

## Must stay true

A list and a text of the same keys do the same. A list's item may hold several keys, and a space alone is a key.
Something that is neither is refused, and nothing is pressed.

## May change

The refusal's words, which keys exist, and the tool's description.

## Tests

`linux/internal/browser/passkeys_test.go`: `TestKeysCanBeAList`.
