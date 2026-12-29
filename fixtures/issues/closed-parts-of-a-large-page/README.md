# Controls in closed parts of a very large page were left out, unsaid

## What happened

On a server, a page whose document is over 32 MB was listed without the controls in its closed shadow roots, and only the server's log
said so. The same went for those beyond the first 200 on a page, which nothing said. Found by a security review of the limit that caused it (`enormous-script-result`); it wasn't seen in use.

## Ground truth

- No script can find a closed shadow root. Chromium tells of them only with the document around them, attributes and all.
- Pictures written into a page as data make a document that large.
- A picture of the page shows such controls as any other.

## What we decided, and why

The answer says that they weren't looked into, and that a screenshot shows them. Not chosen: taking in a longer document, which needs about ten
times its size in memory; asking for the document in pieces, a call for each element that could have a closed part, for a page this rare.

## Must stay true

- The answer says when closed parts weren't looked into.
- The rest of the page is listed as always, and pages of an ordinary size say nothing of it.

## May change

The wording; and the closed parts may be read after all.

## Tests

`linux/internal/browser/script_test.go`: `TestClosedPartsOfAnEnormousPageAreSaidToBeLeftOut`.
