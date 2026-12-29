# Reading a long list took a call for every two pages

## What happened

On a Linux server, the AI read hundreds of pages of one site with scripts in one open page, and the person had asked for a pause
between two pages. A script was given up on after about 20 seconds, so each call read two pages, and hundreds of calls were
needed. The pause held inside a call only: between two calls the next page was asked for sooner. Each answer also had the text
of the open page, which never changed and which the AI had read: a fifth of all that it read.

## Ground truth

- A script that only waits or fetches doesn't keep the page from being used. Nothing has to stop it.
- The AI was told that the script was stopped, but one that waits went on in the page all the same.
- The text of the open page was the same every time.

## What we decided, and why

- A script that hasn't ended when the call must answer goes on in the page, as a long command does in Shell, and `browser_check`
  gives its result. So one script reads the whole list, and the pause is in its own loop, where nothing comes between.
- One that holds the page in a loop is still stopped: nothing else could use the page.
- After an action, a page that is as the last answer showed it is only named. A look always shows it.

[ADR 0279](../../../docs/adr/0279-a-script-goes-on-after-the-answer-and-a-page-is-shown-once.md) has the alternatives.

## Must stay true

- A script that waits longer than a call goes on to its end, and its result can be had afterwards.
- The pauses of the script's loop are kept from the first page to the last.
- After an action that left the page as it was, the answer doesn't have the page's text again, and says how to see it.

## May change

The wording, the tool's name, how long a call waits before it answers, and how long a result is kept.

## Tests

- Linux: `linux/internal/browser/issues_test.go`, `TestALongListIsReadByOneScript`
- Mac: not changed yet. Its scripts are still given up on at the call's limit.
