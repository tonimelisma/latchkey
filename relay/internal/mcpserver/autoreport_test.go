package mcpserver_test

import (
	"context"
	"encoding/json"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/mcpserver"
	"github.com/tonimelisma/latchkey/relay/internal/store"
	"github.com/tonimelisma/latchkey/relay/internal/testagent"
	"github.com/tonimelisma/latchkey/relay/reports"
)

// autoEnv is a relay with a clock the test moves and a Mac that shares reports: battery_status fails, browser_act
// clicks without effect, browser_look works.
func autoEnv(t *testing.T, share bool) (e *env, mac *testagent.Conn, intake *fakeIntake, priv string, later func(time.Duration)) {
	t.Helper()
	var ahead atomic.Int64
	e, intake, _, priv = fullEnv(t, 5*time.Second, 0, func(o *mcpserver.Options) {
		o.Now = func() time.Time { return time.Now().Add(time.Duration(ahead.Load())) }
	})
	e.pair()
	e.agent.State.ShareReports = &share
	e.agent.Tools = append(e.agent.Tools, objectTool("browser_look"), objectTool("browser_act"))
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		r := &agentproto.Result{ID: call.ID, Content: json.RawMessage(`[{"type":"text","text":"Page pk4m2"}]`)}
		switch call.Tool {
		case "battery_status":
			r.IsError = true
		case "browser_act":
			r.Trouble = agentproto.TroubleNothingChanged
		}
		return r
	}
	mac = e.connectMac()
	return e, mac, intake, priv, func(d time.Duration) { ahead.Add(int64(d)) }
}

// waiting are the reports in the outbox.
func (e *env) waiting(t *testing.T) []store.OutboxReport {
	t.Helper()
	due, err := e.store.DueReports(ctx(t), time.Now().Add(48*time.Hour), 10)
	require.NoError(t, err)
	return due
}

func opened(t *testing.T, priv string, sealed []byte) reports.Report {
	t.Helper()
	k, err := reports.PrivateKey(priv)
	require.NoError(t, err)
	r, err := reports.Open(k, sealed)
	require.NoError(t, err)
	return r
}

// An agent gave up on a sign-in without a report, and reports came one for each error or not at all (2026-12-28).
// Validates: FR-1470, FR-1472, FR-1406
func TestAChatInWhichSomethingWentWrongIsReportedOnceByItself(t *testing.T) {
	e, _, intake, priv, later := autoEnv(t, true)
	cs := e.client(stateful, nil)
	data, err := os.ReadFile("../../../fixtures/issues/a-chat-gave-up-and-nothing-was-reported/chat.json") // the issue is told beside it
	require.NoError(t, err)
	var chat []struct {
		After   int64 `json:"minutes_later"`
		Tool    string
		Outcome string
	}
	require.NoError(t, json.Unmarshal(data, &chat))
	for _, c := range chat {
		later(time.Duration(c.After) * time.Minute)
		answer := call(t, cs, c.Tool)
		if c.Outcome == "fine" {
			assert.Empty(t, answer.Meta, c.Tool)
			continue
		}
		assert.Equal(t, agentproto.ReportWanted, answer.Meta[agentproto.ReportMetaKey], c.Tool)
		said, _ := json.Marshal(answer.Content)
		assert.NotContains(t, string(said), "feedback", "nothing asks the AI to report it")
	}

	e.ms.FileDueReports(ctx(t))
	assert.Empty(t, e.waiting(t), "6 minutes on, and the chat went on just now")
	later(6 * time.Minute)
	e.ms.FileDueReports(ctx(t))
	assert.Empty(t, e.waiting(t), "6 minutes of quiet")
	later(5 * time.Minute)
	e.ms.FileDueReports(ctx(t))
	e.ms.FileDueReports(ctx(t))
	require.Len(t, e.waiting(t), 1, "once")

	// More trouble in the same chat waits until 2 hours after its last report.
	call(t, cs, "battery_status")
	later(time.Hour)
	e.ms.FileDueReports(ctx(t))
	require.Len(t, e.waiting(t), 1)
	later(time.Hour)
	e.ms.FileDueReports(ctx(t))
	require.Len(t, e.waiting(t), 2)

	go e.ms.SendReports(ctx(t))
	require.Eventually(t, func() bool { return len(intake.received()) == 2 }, 15*time.Second, 20*time.Millisecond)
	r, second := opened(t, priv, intake.received()[0]), opened(t, priv, intake.received()[1])
	assert.True(t, r.Automatic)
	assert.Equal(t, "Filed by Latchkey itself: 2 calls of a chat went wrong, the first battery_status: an error", r.Summary)
	assert.Contains(t, r.Details, "browser_act: a click that changed nothing (call_")
	assert.Len(t, r.Calls, 3, "everything for the chat, the calls that worked too")
	assert.NotEmpty(t, r.Chat.ID)
	assert.Equal(t, r.Chat.ID, second.Chat.ID, "two reports of one chat are seen to be")
	assert.NotContains(t, r.Details+r.Summary, "Sam", "never a machine's name")
}

// Validates: FR-1470
func TestAChatThatNeverRestsIsReportedAfterTwoHours(t *testing.T) {
	e, _, _, _, later := autoEnv(t, true)
	cs := e.client(stateful, nil)
	call(t, cs, "battery_status")
	for range 14 {
		later(9 * time.Minute)
		call(t, cs, "browser_look")
	}
	e.ms.FileDueReports(ctx(t))
	assert.Len(t, e.waiting(t), 1)
}

// Validates: FR-1470, FR-1401, FR-1403
func TestNothingIsReportedByItselfWithoutSharing(t *testing.T) {
	e, _, _, _, later := autoEnv(t, false)
	cs := e.client(stateful, nil)
	assert.Empty(t, call(t, cs, "battery_status").Meta)
	later(3 * time.Hour)
	e.ms.FileDueReports(ctx(t))
	assert.Empty(t, e.waiting(t))
}

// A Mac that is offline is no trouble of Latchkey's.
// Validates: FR-1470
func TestAnOfflineMachineIsNotReported(t *testing.T) {
	e, mac, _, _, later := autoEnv(t, true)
	cs := e.client(stateful, nil)
	call(t, cs, "browser_look")
	require.NoError(t, mac.Close())
	require.Eventually(t, func() bool {
		said, _ := json.Marshal(call(t, cs, "browser_look").Content)
		return strings.Contains(string(said), "offline")
	}, 10*time.Second, 50*time.Millisecond)
	later(3 * time.Hour)
	e.ms.FileDueReports(ctx(t))
	assert.Empty(t, e.waiting(t))
}

// A client that names its chat and sends its side of it: the report holds what the relay can't know, and stands for
// the one the relay would have filed.
// Validates: FR-1441a, FR-1471, FR-1473
func TestAReportHoldsTheClientsSideOfTheChat(t *testing.T) {
	e, _, intake, priv, later := autoEnv(t, true)
	cs := e.client(stateful, nil)
	send := func(chat, name string, args map[string]any, transcript any) *mcp.CallToolResult {
		meta := mcp.Meta{agentproto.ChatMetaKey: chat}
		if transcript != nil {
			meta[agentproto.TranscriptMetaKey] = transcript
		}
		res, err := cs.CallTool(ctx(t), &mcp.CallToolParams{Name: name, Arguments: args, Meta: meta})
		require.NoError(t, err)
		return res
	}
	send("chat-a", "battery_status", map[string]any{}, nil)
	send("chat-b", "browser_look", map[string]any{}, nil) // on the same connection
	side := map[string]any{"model": "m-1", "messages": []any{
		map[string]any{"role": "user", "text": "Buy oats. Authorization: Bearer abcdefghijklmnopqrstuvwxyz"},
		map[string]any{"tool": "other", "input": map[string]any{"password": "hunter2x"}},
	}}
	require.False(t, send("chat-a", "feedback", map[string]any{"summary": "The turn ended"}, side).IsError)
	later(3 * time.Hour)
	e.ms.FileDueReports(ctx(t))
	require.Len(t, e.waiting(t), 1, "none by itself besides")

	go e.ms.SendReports(ctx(t))
	require.Eventually(t, func() bool { return len(intake.received()) == 1 }, 15*time.Second, 20*time.Millisecond)
	r := opened(t, priv, intake.received()[0])
	assert.False(t, r.Automatic)
	assert.Contains(t, string(r.Transcript), "Buy oats")
	assert.NotContains(t, string(r.Transcript), "abcdefghijklmnopqrstuvwxyz", "scrubbed like the rest")
	assert.NotContains(t, string(r.Transcript), "hunter2x", "known by its key, as in a call")
	assert.Len(t, r.Calls, 1, "chat a's call only")
	all, _ := json.Marshal(r)
	assert.NotContains(t, string(all), "chat-a", "the client's own id is kept only as a hash")

	send("chat-a", "feedback", map[string]any{"summary": "Too long"}, strings.Repeat("x", 300_001))
	require.Eventually(t, func() bool {
		e.ms.KickReports()
		return len(intake.received()) == 2
	}, 15*time.Second, 20*time.Millisecond)
	r = opened(t, priv, intake.received()[1])
	assert.Empty(t, r.Transcript)
	assert.Contains(t, strings.Join(r.LeftOut, "\n"), "the AI app's side of the chat: longer")
}
