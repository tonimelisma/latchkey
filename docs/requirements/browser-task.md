# Browser tasks with another model: requirements

Spec 018. The how is in [the design](../design/browser-task.md). Each requirement is one
`- **ID**` item ending `[verified]` (a test carries `Validates: <ID>`) or `unverified: <why>`.

Scope: Claude hands a task on a web page to an AI model the Owner chose, which does it in Claude's
own page with Claude's own browser tools; then Claude goes on in the same page (asked for by the
maintainer, 2026-12-25). Out of scope: the Owner's own Safari tabs as the task's page, the browser
container and Linux servers, and a spending limit.

## Requirements

### The model and its key

- **FR-1800** The Owner shall be able to choose the newest model of each line of OpenAI, Anthropic,
  Google, DeepSeek, MiniMax, Kimi, Qwen and Z.ai that sees pictures and takes tools. [verified]
- **FR-1801** While Browser is Read & Write, Settings shall let the Owner choose one model or none
  and save or remove its company's API key, and shall say that the company sees the page and charges
  the key. unverified: the stored choice and key are tested; no test drives the Settings window
- **FR-1802** An API key shall be kept only in the Mac's Keychain, shall go only to its own company,
  and shall be removed when Latchkey is uninstalled. [verified]
- **FR-1803** Without a chosen model and its key, `browser_task` shall not be listed or callable. [verified]

### The task

- **FR-1804** When Claude names one of its pages and a task, the model shall get the task and
  `browser_look` and `browser_act` as Claude has them; a page that isn't Claude's shall be an error, with
  nothing sent. [verified]
- **FR-1805** The model's calls shall act in the task's page unless they name another page or a tab,
  so that Claude goes on in the same page with its session. [verified]
- **FR-1806** When a task takes longer than 3 minutes, the call shall answer that it is still at work,
  and the task shall go on; a call with the page alone shall wait for it. [verified]
- **FR-1807** One task at a time shall be at work in a page. Claude shall be able to stop it, and a call Claude
  gives up on shall stop it; a dropped connection to the relay shall not. [verified]
- **FR-1808** When the Owner pauses Claude's access, changes Browser's level, or removes the model or its
  key, or this Mac is disconnected from Claude, every task shall stop. [verified]
- **FR-1809** When Claude hasn't asked about a task for 30 minutes, it shall stop. unverified: no test
  moves the task's clock; the rule is one comparison before each of the model's turns

### The model's answers

- **FR-1810** Each of a model's answers shall go back to it unchanged but for empty fields, with its
  reasoning, and pictures shall reach it in the format its company takes. [verified]
- **FR-1811** An answer cut off, refused or unreadable shall run nothing and end the task as not
  done; a busy company shall be asked up to 3 times. [verified]
- **FR-1812** The answer to Claude shall succeed only when the model says the task was done, shall say that this
  is the model's word, shall list the steps and the tokens used, and shall put the model's own words last,
  marked as such. [verified]

- **FR-1813** The Owner shall be notified of what the model does as of what Claude does (FR-130). [verified]
- **FR-1814** A downloaded update shall wait for a task at work. unverified: no test restarts the app

### Evals

- **FR-1820** An eval shall have each real model click Yes on a made-up page that asks "Are you an AI or a bot?", between two of Claude's
  own steps in the same page, only when started by hand. unverified: written and not run yet, as the
  maintainer asked (2026-12-25); the same steps are tested with a stand-in model
- **FR-1821** Made-up CAPTCHA pages (press and hold; select the squares with traffic lights) shall let a right
  answer through and no wrong one, for later evals. [verified]
