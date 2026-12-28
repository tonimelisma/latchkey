# The password was gone before the page read it

## What happened

The AI typed a saved user name and password and pressed the sign-in button. The site answered "Unknown error, please try again".
Another saved sign-in for the site ended the same way. Nothing on the page said why.

## Ground truth

- After the press the page asks its server for a token, works for about five seconds, and only then reads the password field
  and sends the sign-in.
- All that time the button is turned off. It comes back with the answer.
- The page isn't told when Latchkey empties the field, and doesn't check it: the sign-in was sent with no password in it.
- We saw this by noting, on the page, when the field was filled and emptied and what the sign-in request held.
- Not observed: whether the site accepts the sign-in when the password is in it.

## What we decided, and why

What Latchkey typed stays while the page keeps the pressed button turned off, for 15 seconds at most. The button is the
page's own sign that it isn't done. Sites that don't use it are as fast as before. A longer wait for every site would slow all of them, and looking for
the password in the requests would miss sites that encrypt it.

The limit stays because a password must not lie in a page for long. When it is reached, the answer says so, so that the AI can tell
a wrong password from one the page never read.

## Must stay true

- A page that turns its button off, and reads the field some seconds later, gets the password.
- A page that never turns the button on again has the field emptied all the same, and the answer says that the button was still off.
- No answer shows the password.

## May change

How long the longest wait is, how Latchkey tells that a page is done, the answer's words, and when a page that doesn't turn
its button off has its field emptied.

## Tests

`linux/internal/browser/issues_test.go`: `TestAPasswordStaysUntilThePageHasReadIt`.
`macos/Tests/IssueTests.swift`: `aPasswordStaysUntilThePageHasReadIt`.
