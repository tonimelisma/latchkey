# Test strategy and two ways to work: design

GOVERNS: `script/ci` `script/release` `.githooks/` `macos/scripts/`

Spec 016's plan. What it must do: [requirements/test-strategy.md](../requirements/test-strategy.md). Each decision Dn is an ADR, linked
where the decision stood.

What and why: `docs/requirements/test-strategy.md`; evidence:
`docs/research/2026-11-25-test-strategy.md`.

## Shape

```
every change ─ cloud / local ───────── 1 Fast: Go + Swift unit, fake clocks, golden messages              (gates)
every push ─── the developer's Mac ──── 2 Integration: one harness (relay/internal/e2e), real MCP client   (gates)
the maintainer asks ──── the maintainer's Mac ──────────── 3 the requester's conditions: locked, lid closed, his accounts
```

## Decisions

### D1. Fast layer gates, on fake clocks (FR-1601, FR-1602)

Decision record: [ADR 0174](../adr/0174-fast-layer-gates-on-fake-clocks.md).

### D2. One end-to-end harness (FR-1603, FR-1604)

Decision record: [ADR 0175](../adr/0175-one-end-to-end-harness.md).

### D3 and D4. No virtual Mac (FR-1607)

Decision record: [ADR 0259](../adr/0259-no-virtual-mac-and-a-small-docker.md), which replaced the sandbox Mac
([ADR 0176](../adr/0176-the-sandbox-mac.md)) and the evals in it ([ADR 0177](../adr/0177-evals-in-the-same-sandbox.md)).
FR-1607 stays: a development build never offers to move itself into Applications (`AppLocation`).

### D5. Retire the hand-run kits (FR-1609)

Decision record: [ADR 0178](../adr/0178-retire-the-hand-run-kits.md).

### D6. Two ways to work (spec: the maintainer's choices)

Decision record: [ADR 0179](../adr/0179-two-ways-to-work.md).

### D7. Checks and releases on the developer's Mac (FR-1601, FR-1613)

Decision record: [ADR 0256](../adr/0256-checks-and-releases-run-on-the-developers-mac.md). `script/ci parts` lists the parts and what each
depends on. A part's record is a file in the clone's git folder named for the hash of that content. Beside them
`script/stage start` notes when it last ran, and `pre-merge` refuses when that is over a day ago: it says that the
start stage ran, not that what it showed was fixed.

## Constitution check

- I (no inbound): the checks' machines connect out to a private relay. Pass.
- II (fail fast): the harness and every check have deadlines; fake clocks test them. Pass.
- III (disabled means nonexistent): checked in the integration layer and its unit test. Pass.
- IV (good citizen): no check touches the maintainer's screen, apps or data. Pass.
- V (self-hostable), VI (store the minimum), IX (open source): results stay in the clone; no
  private values in results or logs. Pass.
- VII (test-first on the contracts): the golden protocol messages stay in the gating layers.
  Pass.
- VIII (simplicity): seven harnesses to one, five hand kits retired, one place per behavior.
  Pass.
- X (a tool reports): no tool changes. Pass.
