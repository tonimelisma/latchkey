package agent

import (
	"context"
	"fmt"
	"strconv"
	"strings"
	"time"

	"github.com/tonimelisma/latchkey/linux/internal/activity"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// checkpointSlack is how much earlier than the last checkpoint the relay's audit is read from:
// more than a call's longest run (200 seconds), so every row chained after the checkpoint is in
// the pages (agent-protocol.md, "Checkpoints").
const checkpointSlack = 10 * time.Minute

// auditAnswerTimeout bounds the wait for each of the relay's answers.
const auditAnswerTimeout = 30 * time.Second

// auditCheck compares the server's activity log with the relay's audit after each connection
// (FR-1050; agent-protocol.md, "Audit comparison") and records the outcome in the log. It checks
// the relay's chain from this server's record of the last checkpoint and, when the chain holds
// together and every call matches, sends the next checkpoint and records it (FR-634d).
func (a *Agent) auditCheck(ctx context.Context, c *conn, answers <-chan *agentproto.Audit,
	saved <-chan *agentproto.AuditCheckpointSaved,
) {
	if a.cutOffs != nil { // the relay's audit has them, so the log must first
		select {
		case <-a.cutOffs:
		case <-ctx.Done():
			return
		}
	}
	entries, _, err := a.Log.Files().Calls(time.Time{}, time.Time{})
	if err != nil {
		return
	}
	var since time.Time
	for _, e := range entries {
		if e.Kind == "call" && e.CallID != "" {
			since = e.At
			break
		}
	}
	if since.IsZero() {
		return // nothing logged yet to compare
	}
	record, err := a.Log.Files().LastCheckpoint()
	if err != nil {
		a.Log.Problem("audit", "Audit check not possible: the log's last checkpoint can't be read")
		return
	}
	if record != nil {
		if from := time.UnixMilli(record.RelayTime).Add(-checkpointSlack); from.After(since) {
			since = from
		}
	}
	var pages []agentproto.AuditEntry
	var witness *agentproto.AuditWitness
	var relay []activity.RelayEntry
	next := activity.AuditSince(since).UnixMilli()
	for page := 0; page < 1000; page++ {
		id := fmt.Sprintf("a%d", page)
		if err := c.send(ctx, &agentproto.AuditRequest{ID: id, Since: next, Limit: agentproto.MaxAuditEntries}); err != nil {
			return
		}
		var got *agentproto.Audit
		select {
		case <-ctx.Done():
			return
		case got = <-answers:
		case <-time.After(auditAnswerTimeout):
			a.Log.Problem("audit", "Audit check: the relay didn't answer")
			return
		}
		witness = got.Witness
		pages = append(pages, got.Entries...)
		for _, e := range got.Entries {
			relay = append(relay, activity.RelayEntry{CallID: e.CallID, At: time.UnixMilli(e.At), Outcome: e.Outcome})
		}
		if got.NextSince == nil {
			break
		}
		next = *got.NextSince
	}
	relay = activity.FromLogStart(relay, since, entries)
	a.mu.Lock()
	running := map[string]bool{}
	for id := range a.running {
		running[id] = true
	}
	a.mu.Unlock()
	cutoff := time.Now().Add(-time.Minute) // calls in the last minute may still be finishing
	var recent []activity.Entry
	for _, e := range entries {
		if !e.At.Before(since) && e.At.Before(cutoff) {
			recent = append(recent, e)
		}
	}
	var settled []activity.RelayEntry
	for _, r := range relay {
		if r.At.Before(cutoff) {
			settled = append(settled, r)
		}
	}
	missingHere, missingThere := activity.Compare(recent, settled, running)
	head, broken := chainHead(record, witness, pages)
	switch {
	case broken != "":
		a.Log.Private("audit", true,
			fmt.Sprintf("Audit check: the relay's audit doesn't hold together: %s (%d calls in the relay's audit aren't in this log: %s; %d logged calls aren't in the relay's audit: %s)",
				broken, len(missingHere), strings.Join(missingHere, ", "), len(missingThere), strings.Join(missingThere, ", ")),
			"Audit check: the relay's audit doesn't hold together: "+broken)
		return // no checkpoint past a break
	case len(missingHere) == 0 && len(missingThere) == 0:
		if len(settled) == 0 {
			a.Log.Event("audit", "Audit check: no calls to compare")
		} else {
			a.Log.Event("audit", "Audit check: all %d calls match the relay's audit", len(settled))
		}
		// Only after a clean check: the next check starts near the checkpoint, so one past a
		// difference would stop reporting it.
		a.checkpoint(ctx, c, head, saved)
	default: // call IDs for the Owner only (FR-1053)
		a.Log.Private("audit", true,
			fmt.Sprintf("Audit check: %d calls in the relay's audit aren't in this log (%s); %d logged calls aren't in the relay's audit (%s)",
				len(missingHere), strings.Join(missingHere, ", "), len(missingThere), strings.Join(missingThere, ", ")),
			fmt.Sprintf("Audit check: %d calls in the relay's audit aren't in this log; %d logged calls aren't in the relay's audit",
				len(missingHere), len(missingThere)))
	}
}

// chainHead checks the relay's pages from this server's record of the last checkpoint and
// compares the relay's witness with that record (FR-634d). It returns the newest relay row, the
// next checkpoint, or why the relay's audit doesn't hold together.
func chainHead(record *activity.Checkpoint, witness *agentproto.AuditWitness, pages []agentproto.AuditEntry) (*activity.Checkpoint, string) {
	from := activity.Checkpoint{}
	if record != nil {
		from = *record
		if witness == nil || witness.RelaySeq != record.RelaySeq || witness.RelayHash != record.RelayHash {
			return nil, "the relay's record of the last checkpoint isn't this server's"
		}
	}
	seq, hash, err := agentproto.VerifyAuditChain(from.RelaySeq, from.RelayHash, from.RelayTime, pages)
	if err != nil {
		return nil, err.Error()
	}
	return &activity.Checkpoint{RelaySeq: seq, RelayHash: hash}, ""
}

// checkpoint sends the newest relay row this check verified and records it once the relay kept
// it. A relay without chained rows yet gets none. A server's log has no chain of its own, so the
// agent part is empty.
func (a *Agent) checkpoint(ctx context.Context, c *conn, head *activity.Checkpoint, saved <-chan *agentproto.AuditCheckpointSaved) {
	if head == nil || head.RelaySeq == 0 {
		return
	}
	id := "k" + strconv.FormatInt(time.Now().UnixNano(), 36)
	if err := c.send(ctx, &agentproto.AuditCheckpoint{
		ID: id, RelaySeq: head.RelaySeq, RelayHash: head.RelayHash,
		AgentTime: time.Now().UnixMilli(),
	}); err != nil {
		return
	}
	for {
		select {
		case <-ctx.Done():
			return
		case got := <-saved:
			if got.ID != id {
				continue
			}
			if !got.Saved {
				a.Log.Problem("audit", "Audit checkpoint refused: the relay doesn't have row %d as this server checked it", head.RelaySeq)
				return
			}
			head.RelayTime = got.RelayTime
			text := fmt.Sprintf("Audit checkpoint saved: relay row %d", head.RelaySeq)
			_ = a.Log.Add(activity.Entry{Kind: "event", Category: "audit", Text: text, Public: text, Checkpoint: head})
			return
		case <-time.After(auditAnswerTimeout):
			a.Log.Problem("audit", "Audit checkpoint not saved: the relay didn't answer")
			return
		}
	}
}
