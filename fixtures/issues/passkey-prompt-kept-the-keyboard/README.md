# A passkey prompt kept the keyboard

## What happened

On a server, the AI filled in a sign-in page's name and pressed Enter. Every key was refused with "doesn't take the
keyboard", though the field was visible and held the name. A click on the page's button changed nothing either. The AI
got on only by running a script in the page.

## Ground truth

- The page asks the browser for a passkey by itself, without the person choosing one.
- Chromium answers with a window of its own. On a server nobody sees that window, and it takes the keyboard from the page
  until it is closed.
- Making the page believe that it has the focus hides this: the page says yes, and the keys still go to the window.

## What we decided, and why

The server's browser opens no window for a passkey. The site's question ends at its own time limit, as on a computer
without a passkey. Tried and not chosen:

- An emulated passkey device refuses at once, but also lets a site make a passkey that is lost with the page.
- Making the page believe that it has the focus: the keys still go to the window.

## Must stay true

After a site asks for a passkey, a key pressed in a field arrives in that field.

## May change

How the browser is kept from opening the window, what the site is told, and the answer's wording. If the server can hold
passkeys one day, the question may get an answer: the keyboard still has to stay with the page.

## Tests

`linux/internal/browser/passkeys_test.go`: `TestASiteThatAsksForAPasskeyLeavesTheKeyboard`.
