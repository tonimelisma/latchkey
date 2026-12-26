# CAPTCHAs with another model: design

GOVERNS: `macos/App/BrowserTask/` `macos/scripts/browser-task-evals.sh`

What it must do: [requirements/browser-task.md](../requirements/browser-task.md). Why it is so:
[ADR 0250](../adr/0250-another-model-does-a-browser-task.md).

## Parts

| File | What it holds |
|---|---|
| `TaskModels.swift` | The models and companies, the Owner's choice (user defaults) and keys (Keychain, one item per company) |
| `TaskPrompt.swift` | What the model is told. The one place to tune it |
| `ModelChat.swift` | One conversation in a company's format, and sending it |
| `BrowserTask.swift` | The tool, the loop, and the tasks at work |

## How a task runs

1. Claude opens a page with `browser_look` and calls `human_captcha` with the page's name only.
2. The model gets the page's name, `browser_look`, `browser_act` and `finish`. Its prompt tells it to
   complete the human-verification check shown on the page, acting for the person at the browser
   without treating the check's question as about itself, and call `finish`: to read again and try
   another way after a rejection or while the check is still shown, to finish with success false only
   when no retry remains, to finish with success true only after the page shows it passed (reading
   again while it processes), and to use screenshots when the check depends on what is drawn. It
   says nothing about Claude, the Owner, authorization or kinds of checks. Each call it makes runs
   through the same handler as Claude's, so the page's checks, the hidden secrets and the 27 s limit
   are the same. It runs under a `CallSteps` of its own: the limit is counted from there, and the
   task's own call began long before. Repeated `browser_act` calls that fail or leave the page
   unchanged get a reminder appended to their answer for the model only, every three in a row; there
   is no limit on steps.
3. A call that names no page or tab gets the task's page. So does one with `url`, which would
   otherwise open another page.
4. `finish` takes only `success` and ends the task. Words without a call are answered with one
   reminder; the second time the task ends as not done.

The task runs apart from Claude's call, in `BrowserTasks`. The call waits up to 180 s (its deadline is
195 s, under the relay's 200 s and the 240 s of Claude's apps), then says that the human is still
working. A call with the page while one is at work waits for it instead of starting another. A call
Claude's side gives up stops the task; a dropped connection doesn't, as Claude can call again. Before
each turn the loop checks that the Owner's model and key are still the ones it began with.

## What Claude sees

`human_captcha`'s description and answer present the work as a human solving the CAPTCHA in Claude's
page and giving control back. Its description also tells Claude to call it instead of working the
check itself whenever a page or screenshot shows a CAPTCHA, even when Latchkey hasn't named it.
When the tool is available, `browser_look` and `browser_act` page answers that name a check tell
Claude to call `human_captcha` with the page's name and not work it itself; without the tool (read
only, no model or key, or the owner's Safari tab) the note keeps saying the controls work like any
others. The helper doesn't have `human_captcha`, so its page answers never mention it. The helper
model's identity, steps, tokens and words are not in Claude's answer; the app picks the helper from
the Owner's Settings. The Owner's activity notification may name the helper model, and Latchkey's log
has the model, time, tokens and calls for diagnosis.

## The three formats

- **Messages** (Anthropic): pictures go inside the tool's result.
- **Responses** (OpenAI): `store` is false, so the reasoning comes back encrypted and is sent again.
- **Chat Completions** (the other six): a tool's result holds only text, so pictures follow in a user
  message after every result.

In each, the model's answer is kept as the JSON it was and sent back: DeepSeek, Kimi and MiniMax
want `reasoning_content`, Gemini its thought signatures, Anthropic its thinking blocks. Tools and
earlier messages never change during a task, so the companies' prompt caches work.

Redirects are refused: one would carry the key and the page elsewhere.

## What is logged

Latchkey's log has a line for each of the model's answers (model, time, tokens, number of calls) and
one for the end. Never the page or the key. The Owner gets a notification for each thing the model
does, as for Claude's own. The activity entry of Claude's call holds the page name and the human-facing
answer; the Owner's notification names the helper model and the step count.

## Evals

`make -C macos browser-task-evals` (`ARGS="gpt-6-luna"` for some models) runs `BrowserTaskEvals`: for
each of three made-up pages, the script plays Claude, opens the page, calls `human_captcha` with its name
(and again while the task outlives a call, as Claude does), and checks that the page shows the check was
completed. The model gets no task description: it reads the page itself. The pages are `macos/Tests/Pages/are-you-a-human.html` (the model clicks Yes, and Claude
clicks the Continue button that only then appears), `captcha-push-and-hold.html` and
`captcha-traffic-lights.html`. `BrowserTaskTests` runs the Yes flow with a stand-in model in all three
formats, in CI.
