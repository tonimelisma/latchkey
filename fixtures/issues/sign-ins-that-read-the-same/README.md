# Two saved sign-ins read the same

## What happened

The list of saved sign-ins showed two lines for a site, word for word the same. The AI had no way to choose. Latchkey
typed the first without a word about the second, the first try failed, and nobody could tell whether it was the wrong one of the two.

## Ground truth

- A person's exported passwords hold several entries for one site and user name: an old password, or the same one saved twice.
- Only the password, the code generator or the title differ, and the AI is never shown a password.
- Which one is right can't be known before the site is asked.

## What we decided, and why

Sign-ins with one site and user name that differ in the password or the code generator get a number, with the title, and
the AI names the number. One that differs in nothing but the title is listed once. Asked for a password without a number,
Latchkey types nothing and gives the choices: the first was typed without a word before, and nobody knew of the second.

## Must stay true

- The AI can tell the entries apart and can choose each one.
- No password is typed while it is unclear which is meant.
- The same sign-in saved twice counts once.
- No answer holds a password.

## May change

The numbering, the wording and the order, or another way to tell them apart.

## Tests

`linux/internal/browser/logins_test.go`: `TestSignInsWithTheSameUserNameAreToldApart` reads `sign-ins.json`. The Mac's
`signInsWithTheSameUserNameAreToldApart` in `macos/Tests/SignInFillTests.swift` checks the same with its own list.
