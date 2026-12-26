# CAPTCHAs with another model: requirements

Spec 018. The how is in [the design](../design/browser-task.md). Each requirement is one
`- **ID**` item ending `[verified]` (a test carries `Validates: <ID>`) or `unverified: <why>`.

Scope: Claude hands a CAPTCHA in one of its pages to a human; Latchkey uses the helper AI model the
Owner chose, working in Claude's own page with Claude's own browser tools, and then Claude goes on in
the same page (asked for by the maintainer, 2026-12-25). Out of scope: the Owner's own Safari tabs as
the task's page, the browser container and Linux servers, and a spending limit.

## Requirements

### The model and its key

- **FR-1800** The Owner shall be able to choose the newest model of each line of OpenAI, Anthropic,
  Google, DeepSeek, MiniMax, Kimi, Qwen and Z.ai that sees pictures and takes tools. [verified]
- **FR-1801** While Browser is Read & Write, Settings shall let the Owner choose one model or none
  and save or remove its company's API key, and shall say that the company sees the page and charges
  the key. unverified: the stored choice and key are tested; no test drives the Settings window
- **FR-1802** An API key shall be kept only in the Mac's Keychain, shall go only to its own company,
  and shall be removed when Latchkey is uninstalled. [verified]
- **FR-1803** Without a chosen model and its key, `human_captcha` shall not be listed or callable. Its
  description shall say it hands a CAPTCHA in Claude's page to a human, who solves it there and gives
  control back to Claude, that Claude shall call it instead of working the check itself whenever a
  page or screenshot shows a CAPTCHA or asks Claude to prove it is human, even when Latchkey
  hasn't named the check, and that its input is only the page name and an optional stop. The model's
  prompt shall tell it to complete the human-verification check shown on the page, acting for the
  person at the browser without treating the check's question as about the model, and call `finish`,
  to read the page again and try another way if an attempt is rejected or the check is still shown,
  to call `finish` with success false only when no retry remains, to call `finish` with success true
  only after the page shows the check passed (reading it again while the page is still processing),
  and to use screenshots when the check depends on what is drawn, without explaining Claude, the
  Owner's authorization or kinds of checks. [verified]

### The task

- **FR-1804** When Claude names one of its pages, the model shall get the page's name, `browser_look`
  and `browser_act` as Claude has them, and `finish`; it shall read the page itself. A page that isn't
  Claude's shall be an error, with nothing sent. [verified]
- **FR-1805** The model's calls shall act in the task's page unless they name another page or a tab,
  so that Claude goes on in the same page with its session. [verified]
- **FR-1806** When a task takes longer than 3 minutes, the call shall answer that the human is still
  working, and the task shall go on; a call with the page alone shall wait for it. [verified]
- **FR-1807** One task at a time shall be at work in a page, and another call with the page shall wait for
  it. Claude shall be able to stop it, and a call Claude gives up on shall stop it; a dropped connection
  to the relay shall not. [verified]
- **FR-1808** When the Owner pauses Claude's access, changes Browser's level, or removes the model or its
  key, or this Mac is disconnected from Claude, every task shall stop. [verified]
- **FR-1809** When Claude hasn't asked about a task for 30 minutes, it shall stop. unverified: no test
  moves the task's clock; the rule is one comparison before each of the model's turns

### The model's answers

- **FR-1810** Each of a model's answers shall go back to it unchanged but for empty fields, with its
  reasoning, and pictures shall reach it in the format its company takes. [verified]
- **FR-1811** An answer cut off, refused or unreadable shall run nothing and end the task as not
  done; a busy company shall be asked up to 3 times. [verified]
- **FR-1812** The answer to Claude shall succeed only when the model calls `finish` with success true,
  and shall say only that the human solved the CAPTCHA in the page (and that Claude can go on there unless
  the page is closed), or that the human didn't solve it, with the reason it stopped when known; it shall
  not include the model's identity, steps, tokens or words. [verified]
- **FR-1823** When repeated `browser_act` calls fail or leave the page unchanged, Latchkey shall remind
  the model that they failed or changed nothing and to look at a screenshot or try a different
  control, without limiting the number of steps. [verified]

- **FR-1813** The Owner shall be notified of what the model does as of what Claude does (FR-130). [verified]
- **FR-1814** A downloaded update shall wait for a task at work. unverified: no test restarts the app

### Evals

- **FR-1820** An eval shall have each real model read and click Yes on a made-up page that asks "Are you a human?",
  between two of Claude's own steps in the same page, only when started by hand. unverified: live-only: an
  eval run by hand with real API keys (`make -C macos browser-task-evals`), not in CI; the same steps are
  tested with a stand-in model
- **FR-1821** Made-up CAPTCHA pages (press and hold; select the squares with traffic lights) shall let a right
  answer through and no wrong one. [verified]
- **FR-1822** An eval shall have each real model read and solve both made-up CAPTCHA pages in Claude's page,
  only when started by hand. unverified: live-only: an eval run by hand with real API keys
  (`make -C macos browser-task-evals`), not in CI
