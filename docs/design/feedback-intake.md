# Problem reports to the developer: design

GOVERNS: `relay/cmd/latchkey-intake/` `relay/cmd/latchkey-reports/` `relay/internal/intake/`

Spec 014's plan. What it must do: [requirements/feedback-intake.md](../requirements/feedback-intake.md). Each decision Dn is an ADR, linked
where the decision stood.

Built 2026-11-23. Choices and options: `docs/research/2026-11-23-feedback-intake.md`.

## D1. The setting (FR-1400 to FR-1403)

Decision record: [ADR 0157](../adr/0157-the-setting.md).

## D2. Asking the AI (FR-1401, FR-1405, FR-1406)

Decision record: [ADR 0158](../adr/0158-asking-claude.md).

## D3. Filing on the relay (FR-1410 to FR-1416)

Decision record: [ADR 0159](../adr/0159-filing-on-the-relay.md).

## D4. The intake (FR-1420 to FR-1425)

Decision record: [ADR 0160](../adr/0160-the-intake.md).

## D4a. Name and hosting (FR-1426)

Decision record: [ADR 0161](../adr/0161-name-and-hosting.md).

## D5. The developer's agent (FR-1430, FR-1431)

Decision record: [ADR 0162](../adr/0162-the-developers-agent.md).

## D6. Tests

Decision record: [ADR 0163](../adr/0163-tests.md).

## D7. Everything for that chat (FR-1440 to FR-1456; 2026-11-25)

Decision record: [ADR 0164](../adr/0164-everything-for-that-chat.md), amended by
[ADR 0204](../adr/0204-a-closed-page-stays-in-reports-for-30-minutes-and-a-sites-cookie-changes-in-a-row-are-one-line.md).

## D8. Fast reports that show what happened (FR-1457 to FR-1460; 2026-11-29)

Decision record: [ADR 0203](../adr/0203-problem-reports-build-fast-answer-in-bounded-time-and-keep-late-answers.md):
secrets found where a match can start, one read of the trace, size before scrubbing, the call
bounded at the part deadline plus 10 s, late answers and each answer's size and transfer time in
the trace, one log line per report with each phase's time.

## D9. Reports without the AI (FR-1470 to FR-1473; 2026-12-28)

Decision record: [ADR 0276](../adr/0276-the-relay-files-problem-reports-by-itself.md). The relay notes trouble as a call ends (`noteCall`), in `report_chats`,
and files what is due each minute, in the loop that sends reports (`relay/internal/mcpserver/autoreport.go`).

## Constitution check

- I (no inbound to the Mac): unchanged; the Mac takes no part in delivery.
- II (fail fast): `feedback` answers within the machines' part deadline (10 s, D7) and 10 s more (D8), however slow building the report is; delivery runs in the background with limits.
- III (off is gone): FR-1401.
- IV (never disturb): nothing on the Mac's screen except the setting itself.
- V (self-hostable): relays and the intake are both self-hostable; operators choose where
  reports go.
- VI (store the minimum): no readable report anywhere but the developer's session; the relay
  holds sealed bytes for at most 7 days; page records (a closed page's for 30 minutes,
  [ADR 0204](../adr/0204-a-closed-page-stays-in-reports-for-30-minutes-and-a-sites-cookie-changes-in-a-row-are-one-line.md))
  and the relay's log ring are memory only. `report_chats` holds only tools' names, call ids, times, the app's name and the chat's session.
- VII (test-first): D6, written first.
- VIII (simplicity): one new small program; the standard library's HPKE.
- IX (open): no new dependencies.
