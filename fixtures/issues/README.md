# Issues, as fixtures

One folder per issue: what made it happen (a page, data), and a `README.md` that says what the issue was and why we
decided what we did. The tests read these files, on every platform the issue concerns, so an issue can't come back unseen.

Everything here is made up. A page is rebuilt from what mattered in the real one, never copied: no person, company,
site, product, address, account, message or report ID, and no words that would tell which it was.

Each `README.md` has these parts:

- **What happened**: what the AI did, what it was answered, what went wrong for the person.
- **Ground truth**: how the page or data behaves, as observed. It isn't ours to change. What was not observed is said too.
- **What we decided, and why**: our answer to it, and what we chose against. A later decision may replace it: then
  change this part and say why. Only reasons we had at the time: where none was recorded, say so rather than guess.
- **Must stay true**: the least that keeps the issue from coming back. A test checks this and no more.
- **May change**: what a test must not hold still, such as wording, order, timing and new information in an answer.
- **Tests**: which ones read it.

When a test here fails after a change, read its issue first. If something under "Must stay true" broke, the change is
wrong. If only something under "May change" did, the test asks too much: fix the test.
