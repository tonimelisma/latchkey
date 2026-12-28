# 0271. A script without an end is stopped with its web process

- Status: accepted
- Date: 2026-12-27

## Context and problem

A script the AI runs in Latchkey's own browser can have no end (`while (true) {}`). The call is answered at its
limit, but the script went on, and every later call on that page ran out its time too. Requirement: FR-463c.

## Decision drivers

- The page can be used again without the AI closing it.
- Never send a form again, and never run the script twice.
- Lose as little as possible of what is in the page.

## Considered options

### End the page's web process and load the address of the page shown (chosen)

- Good: works for any script; the page is back at its address with its sign-in.
- Bad: what was typed or changed in the page is gone; a page that came from a form is asked for as a plain visit.
- Failure modes: a window that shares the process ends with it, and is loaded the same way.

### Stop only the script

WebKit on macOS 27.2.1 was searched for one (2026-12-27, the methods of its view, process pool and configuration):

- `stopLoading`, suspending the page and suspending media don't end a script that runs.
- JavaScriptCore's own time limit for scripts isn't reachable from the app: scripts run in the web process.
- `_webProcessIsResponsive` only says whether it answers.

What does end it ends the web process: `_killWebContentProcess`, `_killWebContentProcessAndResetState`, and the pool's
own. So there is no gentler way known.

### Reload the page

- Bad: WebKit's reload sends the form again when the page came from one.

### Leave the page and say it is stuck

- Bad: the AI has to close the page and open it again, which loses the same and more.

## Decision

End the web process. The maintainer accepted losing what was typed if WebKit had no gentler way (2026-12-27).

- Only once the call was given up, and the page then doesn't answer a trivial question within 3 seconds. A script that
  only waits (a Promise) leaves the page answering, and it is left as it is.
- The address loaded is that of the page the script ran in, never one the script had sent the page to: asking for that
  again could buy something twice.
- A page that came while Latchkey asked is left as it is, and an address the AI opens meanwhile waits for the script's
  end and is loaded instead of the old one.
- A page whose web process ended for another reason is now loaded by its address too, not reloaded.
- The next answer says that the page was loaded again and what is gone.

## Consequences

- An endless script costs the call's limit, 3 seconds and one load.
- A page at an address that only a form's answer has may show something else than before; so may one whose
  scripts changed its address without loading it (`history.replaceState`).

## Confirmation

`RegressionServerCasesTests`: `aScriptWithoutAnEndIsStopped`, `stoppingAScriptSendsNoFormAndNoScriptAgain` (also with a
window that shares the process) and `stoppingAScriptDoesNotAskAgainForWhereItSentThePage`, which count what the
server was asked for; `RegressionStolenKeysTests`: `anAddressOpenedWhileAScriptIsStoppedIsAskedForOnce`,
`aPageThatCameMeanwhileIsLeft`, `aCallThatWaitedAndEndedDoesNothing` (FR-463c).

## Retirement proof

WebKit offers a way to end a running script alone, and those tests pass with it.

## Reversal plan

Remove `LockedBrowser.stopScript` and `endScript`; an endless script then blocks its page until it is closed.
