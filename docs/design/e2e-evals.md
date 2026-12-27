# End-to-end checks: design

GOVERNS: `relay/cmd/e2e/` `relay/e2e/`

Spec 015's plan. What it must do: [requirements/e2e-evals.md](../requirements/e2e-evals.md). Each decision Dn is an ADR, linked
where the decision stood.

Status: Approved on 2026-11-24; open items are GitHub issues. Requirements: `docs/requirements/e2e-evals.md`. Findings and the
low-level choices Claude made: `docs/research/2026-11-24-e2e-evals.md`.

## Shape

```
script/ci, part e2e (reported)
  pick: changed paths → capabilities
  relay, linux, browser: a private relay, the real Linux program on Debian, a real MCP client
by hand, on a Mac made for it
  mac: the Mac app's real tools (E2EHostTests), local pages, a real MCP client
```

## Decisions

### D1. One program, `relay/cmd/e2e` (FR-1500 to FR-1506)

Decision record: [ADR 0165](../adr/0165-one-program-relay-cmd-e2e.md).

### D2. Picking what runs (FR-1500, FR-1502, FR-1504)

Decision record: [ADR 0166](../adr/0166-picking-what-runs.md).

### D3. The per-pull-request workflow (FR-1501 to FR-1506)

Decision record: [ADR 0167](../adr/0167-the-per-pull-request-workflow.md); they run in `script/ci` (part `e2e`)
since [ADR 0256](../adr/0256-checks-and-releases-run-on-the-developers-mac.md).

### D4. Tool snapshots (FR-1504)

Decision record: [ADR 0168](../adr/0168-tool-snapshots.md).

### D5 to D8. No virtual Mac and no AI-driven tasks

Decision record: [ADR 0259](../adr/0259-no-virtual-mac-and-a-small-docker.md), which replaced the weekly run, its
image, its results and its tasks (ADRs [0169](../adr/0169-the-weekly-run.md) to [0172](../adr/0172-tasks.md)).

### D9. Releases and the requester's conditions (FR-1540, FR-1541)

Decision record: [ADR 0173](../adr/0173-releases-and-the-requesters-conditions.md).

## Constitution check

- I (outbound only): the Mac app dials out to a relay on the same runner or inside the copy;
  nothing listens for connections from outside. Pass.
- II (fail fast): every check has a deadline; an offline-machine
  answer is itself checked. Pass.
- III (disabled means nonexistent): checked on both runners (a capability turned off vanishes
  from the list and the snapshot). Pass.
- IV (good citizen, never disturb): nothing touches the maintainer's apps, data or screen. Pass.
- V (self-hostable): nothing in the product depends on these. Pass.
- VI (store the minimum): the checks' relay and its data are deleted. Pass.
- VII (test-first, real MCP client): this spec is that, end to end. Pass.
- VIII (simplicity): one new program (`relay/cmd/e2e`, D1), no outside framework. Pass.
- IX (open source): no new dependency in the relay or app. Pass.
- X (a tool reports; the AI judges): no tool changes. Pass.
