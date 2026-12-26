# Browser tasks with another model: design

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

1. Claude opens a page with `browser_look` and calls `browser_task` with the page's name and the task.
2. The model gets the prompt, the task, `browser_look`, `browser_act` and `finish`. Each call it makes runs
   through the same handler as Claude's, so the page's checks, the hidden secrets and the 27 s limit
   are the same. It runs under a `CallSteps` of its own: the limit is counted from there, and the
   task's own call began long before.
3. A call that names no page or tab gets the task's page. So does one with `url`, which would
   otherwise open another page.
4. `finish` ends the task. Words without a call are answered with one reminder; the second time the
   task ends as not done.

The task runs apart from Claude's call, in `BrowserTasks`. The call waits up to 180 s (its deadline is
195 s, under the relay's 200 s and the 240 s of Claude's apps), then says that the task is still at
work. A call Claude's side gives up stops the task; a dropped connection doesn't, as Claude can call
again. Before each turn the loop checks that the Owner's model and key are still the ones it began with.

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
one for the end. Never the task, the page or the key. The Owner gets a notification for each thing the model does,
as for Claude's own. The activity entry of Claude's call holds the
task and the list of steps.

## Evals

`make -C macos browser-task-evals` (`ARGS="gpt-6-luna"` for some models) runs `BrowserTaskEvals`: the
script plays Claude, opens the page, hands the task over, checks that the page got the Yes, and clicks a
button that only then appears. The page is `macos/Tests/Pages/are-you-a-bot.html`; two CAPTCHA pages beside it
(press and hold, traffic lights) are for later evals. `BrowserTaskTests` runs the same steps with a stand-in model in all
three formats, in CI.
