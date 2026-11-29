# 0203. Problem reports build fast, answer in bounded time, and keep late answers

- Status: accepted
- Date: 2026-11-29
- Amends: [ADR 0164](0164-everything-for-that-chat.md) ("Building the report", "The chat's calls")

## Context and problem

`feedback` took 24, 29, 35, 52 and 68 s in real use, though ADR 0164 waits at most 10 s for a
machine's part. Nothing said where the time went. Reports also missed what mattered: a click
Claude was told had timed out had happened (the relay dropped the late answer); eight image
reads that took 10 to 411 ms on the Mac took 3 to 5.8 s at the relay, and nothing showed the
link's share; every connection event was in the relay's log twice; and a Google access token, a
JWT and a value printed by `az keyvault secret show --query value` went into reports in the
clear. On 2026-11-29 the Mac also gave up on handshakes after about 12 s while the relay
registered those connections 25 to 35 s after they started. Requirements: FR-1442, FR-1448,
FR-1457 to FR-1460 ([requirements/feedback-intake.md](../requirements/feedback-intake.md)),
FR-220 ([requirements/core.md](../requirements/core.md)).

## Measurement first

A test builds a report over a day shaped like the hosted relay's busiest (a 57 MB trace file,
500 calls with 100 images of 400 KB and 400 page texts, a 3.4 MB machine part) and logs each
phase (`TestMeasureFeedbackOnABusyDay`, `LATCHKEY_MEASURE=1`). Before, on a Mac at a load
average of about 300: 58.3 s, of which scrubbing 50.0 s, reading the trace 5.7 s, building the
tree 1.5 s, fitting 0.9 s. The suspect named beforehand, `fit` re-marshalling once per answer
left out, was 0.9 s: its first pass already left out the oldest answers in one go. The cause was
one regexp: the key=value secret pattern, case-insensitive with fourteen alternatives and no
literal prefix, runs at 0.2 to 2 MB/s in Go's regexp engine over every text of the report, the
answers about to be left out included; the machine names' case-insensitive regexps ran at 2 to
4 MB/s over the same texts. Reading the trace went through `Each` four times, and `Each` opens
every line twice (once to sort by time).

## Decision

- **Secrets by their shape** (`internal/mcpserver/blank.go`): each pattern lists the texts a
  match begins with; the scan finds those (ASCII-lowered for the case-insensitive ones) and runs
  the pattern anchored there. A text with the Kelvin sign or the long s, which Go's `(?i)` folds
  onto k and s, is matched whole, so the scan finds exactly what the regexps over the whole text
  find (a randomized test compares the two on 20,000 texts). New patterns: `ya29.…` and JWTs
  (`eyJ….eyJ….…`). A call whose arguments run a command that reads a secret store has its
  answer's text replaced, the machine's copy of it too (by call id), and each line it printed
  that looks like one value is blanked wherever else it appears.
- **Names**: a name's regexp runs only on a text whose `foldKey` (each letter mapped to the
  lowest member of its case-folding orbit) holds the name's.
- **Size before scrubbing**: the oldest answers are left out by their sizes before the report is
  turned into a tree and scrubbed; `fit` leaves out what still doesn't fit.
- **One read of the trace**: `trace.Store.Scan` reads each line once in written order and gives
  where it is; `chatOf` keeps only what joins sessions and each line's place, then `Read`s the
  chat's own lines again (at most 500), so the day is never held in memory. The stored line's
  outer JSON is decoded directly when it is as `encode` writes it.
- **A bound**: the report is built on its own goroutine; `feedback` answers when it is queued or
  at the part deadline plus 10 s (`ReportDeadline`), whichever comes first, saying the report "is
  being encrypted and queued" in the second case; the build goes on and queues it.
- **One log line per report** (`report built`): each phase's milliseconds and what it handled.
- **Late answers** (hub): a timed-out call's id is kept for 10 minutes (at most 256 per
  connection); its answer, if it comes, is logged (`late answer`: call, tool, `late_ms`, bytes)
  and passed to the caller, which traces it under the call's id and start with the outcome
  `late` and `lateMS`. The machine's copy in its part already held it (FR-1444).
- **Delivery**: the hub reads each frame through `websocket.Conn.Reader` and times it from its
  header to its last byte; every answer's trace line holds `answerBytes` and `transferMS`, and a
  frame that took a second or more is logged (`answer arrived slowly`).
- **Events once**: the report keeps the trace's EVENT line, now with the machine's label, and
  leaves out the relay log's line of the same event (marked by its `event` attribute).
- **Handshake steps** (FR-220): one `machine connection` line per connection with the request's
  arrival and the milliseconds to upgrade, challenge, hello, verification, stored state,
  welcome and registration, or how far a failed one got.

## Considered options

- **Cancel the report at the deadline** and file the small version: the report would lose
  exactly the calls and parts that make it useful, for a cost that is now about a second.
- **A faster regexp library** (a DFA engine): a new dependency for four patterns whose matches
  all begin with known text (Constitution IX).
- **Plain-text metadata outside the sealed trace line**, so lines could be skipped unopened: a
  change of the trace format for a pass that now costs half a second.
- **The machine's own finish time in its result** (an exact link time): a protocol change on
  both sides; the frame's transfer time needs only the relay, and the machine's part already has
  its own duration per call for comparison.

## Consequences

Measured after, on the same loaded Mac and data: 1.0 to 1.5 s (trace 0.5 to 0.8 s, scrub 0.2 s,
fit 0.04 to 0.15 s). A report may be queued up to a few seconds after Claude was told so when
the build is slow. Trace lines gain three optional fields and one outcome
([contracts/trace-files.md](../design/contracts/trace-files.md)); a report's calls gain
`answer_bytes`, `transfer_ms`, `late_ms` ([contracts/feedback-intake.md](../design/contracts/feedback-intake.md)).

## Confirmation

`relay/internal/mcpserver/blank_internal_test.go`, `fullreport_internal_test.go`
(`TestOldAnswersGoBeforeScrubbing`), `fullreport_test.go` (`TestFeedbackAnswersWithinItsDeadline`),
`late_test.go`, `relaylog_test.go`, `reportsize_test.go`; `relay/internal/trace/trace_test.go`
(`TestScanReadsEachLineOnceAndReadFindsItAgain`); `relay/internal/hub/delivery_test.go`.
