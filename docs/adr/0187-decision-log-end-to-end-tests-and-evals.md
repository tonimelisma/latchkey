# 0187. Decision log: end-to-end tests and evals

- Status: accepted (each entry keeps its own standing: a later entry or ADR may replace it, and the
  entry says so)
- Date: 2026-11-24 to 2026-11-27 (moved here from the decision log on 2026-11-28)

## Context and problem

Until 2026-11-28 every dated decision was also a row of one decision log, docs/decisions.md,
and most had no ADR of their own (the plans' decisions are ADRs 0002 to 0179, which their rows
name). The log is retired so that every decision lives in an ADR
([ADRs 0182 to 0200](README.md)). This ADR holds, word for word, the log's rows about
end-to-end tests and evals, whose current behavior is in [the e2e-evals requirements](../requirements/e2e-evals.md). Each row keeps its alias `DL-NNN`, its
position in the log, and the date it was decided; code and docs that cited "decisions.md,
<date>" find the row here by its date.

## Decision drivers

- Every decision in one place, an ADR, with nothing lost from the log.
- The behavior each decision produced is stated in the requirements; these rows say when and why.

## Considered options

### One ADR per area, the rows unchanged

- Good: nothing reworded or lost; a reader finds an area's history in one file.
- Bad: an entry is a row, not a full MADR record.
- Failure modes: none for running code; a row whose "Where" names a file that later moved still
  names its old place.

### One ADR per row

- Good: one decision per file.
- Bad: about 425 files of one sentence each, most restating a requirement.
- Failure modes: the index becomes unreadable.

## Decision

One ADR per area, the rows unchanged, in the log's order:

| Alias | Date | Decision | Where |
|---|---|---|---|
| DL-379 | 2026-11-24 | End-to-end tests and evals run in two places: per pull request on GitHub's Linux and macOS runners (scripted checks of the capabilities whose files changed, a real MCP client through a private relay, no Claude), and weekly in a throwaway virtual Mac (Tart, a fresh copy of a prepared image) on the maintainer's Mac with real Claude Code; never nightly; harness in the repository's own Go checks, no promptfoo | ("both", "definitely not nightly. maybe weekly. targeted e2e tests for features that have changed in each PR"; "Only weekly" for Claude tasks), spec 015 FR-1500, FR-1501, FR-1510, FR-1515 |
| DL-380 | 2026-11-24 | Claude-driven eval tasks use the maintainer's Claude subscription (a `claude setup-token` token, kept in his Mac's login keychain for the weekly run), never API credits; none run per pull request | spec 015 FR-1503, FR-1515, research.md |
| DL-381 | 2026-11-24 | Every per-pull-request end-to-end check blocks merging, macOS runner included. Replaced 2026-11-25 (below) | ("All block"), spec 015 FR-1502 |
| DL-382 | 2026-11-24 | The weekly run is started by the maintainer by hand (one command on his Mac, nothing to approve); a cloud session tells him when no run has arrived that week; it never gates a pull request or a release | ("prompt to run it manually if not run that week"; "latchkey should not be a blocker for any PR"), spec 015 FR-1510, FR-1511, FR-1517 |
| DL-383 | 2026-11-24 | Weekly results go to the developer's intake, sealed to the developer's key, read with `latchkey-reports` like problem reports | ("Developer intake"), spec 015 FR-1530, FR-1531 |
| DL-384 | 2026-11-24 | Every tool's name, description and inputs are kept as snapshots in the repository; a difference fails the pull request until the snapshot is updated in the same pull request | ("Yes"), spec 015 FR-1504 |
| DL-385 | 2026-11-24 | The weekly set is about 20 tasks, 3 tries each, on Sonnet, capped at one hour; scored on the end state and forbidden tool calls, no judge | ("~20 tasks × 3 tries"), spec 015 FR-1515, FR-1521, FR-1522 |
| DL-386 | 2026-11-24 | A release counts as checked once its pull request's checks passed; the next weekly run reports on it; no release waits for it; rows needing the maintainer's real Mac stay NOT VERIFIED | ("PR checks + weekly"), spec 015 FR-1540, FR-1541 |
| DL-387 | 2026-11-24 | The Mac tests run from the repository: anyone with a clone runs them on their own Apple silicon Mac (`macos/scripts/eval-image.sh` once, weekly-eval.sh each week); results stay in that clone (`e2e-results/`) for its developer's agent, and go to the developer's intake only with `--send` (the maintainer's runs) | ("make the on your mac tests run from the repo ... anyone else with the repo could also run them from their Mac"; "if someone is running tests, they are a developer, so the results should stay local for their dev agent"), spec 015 FR-1510, FR-1530 |
| DL-388 | 2026-11-24 | The weekly run is the maintainer's to start by hand; a session that sees no result sent this week tells him the one command (`weekly-eval.sh --send`) | ("prompt to run it manually if not run that week"), spec 015 FR-1511 |
| DL-389 | 2026-11-25 | The per-pull-request end-to-end checks are reported, not required: `main`'s ruleset stays as it is; a session merges when they passed or says why not | ("I don't want the checks required"), spec 015 FR-1502, FR-1540 |
| DL-390 | 2026-11-25 | No weekly test Mac run and no reminder for one; the per-pull-request end-to-end checks on GitHub stay; the test Mac's scripts stay in the repository for anyone who starts a run by hand | ("Drop it, keep per-PR checks"), spec 015 FR-1511 withdrawn, FR-1510 and FR-1540 amended |
| DL-417 | 2026-11-26 | The tool snapshots are removed (the saved copies of each tool's name, description and input schema, and every check comparing them, on the Mac, Linux and relay); no test pins a tool's description (supersedes "a changed snapshot blocks merging" of the same day and spec 015 FR-1504) | ("That's a stupid check. Remove it"), spec 015 FR-1504 withdrawn, spec 016 FR-1604 |
| DL-424 | 2026-11-27 | The e2e eval sender (`e2e send`, `evals --send`) reads the developer's private key as `latchkey-reports` does (`keyvault.ReportsKey`): `LATCHKEY_REPORTS_KEY`, else the file `LATCHKEY_REPORTS_KEY_FILE` names, else `latchkey-reports-private-key` (the release vault); no default key file `~/.config/latchkey-reports/developer.key` on disk (every consumer pulls from Key Vault) | (owner's decision), spec 015 `contracts/eval-result.md`, `docs/cloud-sessions.md` |

## Consequences

New decisions get their own ADR; these tables take no new rows. A row replaced later says so in
its own text or in the ADR that replaced it.

## Confirmation

`script/process-check` checks the rows' cited paths and links with every other doc; the
requirements each row names carry their own tests.

## Retirement proof

None needed: this is the record. A row is retired by a new ADR that says it replaces `DL-NNN`.

## Reversal plan

None: the record stays.
