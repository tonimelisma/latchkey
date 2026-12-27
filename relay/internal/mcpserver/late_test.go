package mcpserver_test

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// In real use a click Claude was told had timed out had happened (2026-11-29), and the report
// couldn't show it. The machine's late answer is the call's real outcome in the trace: a report
// holds the timed-out call and, under the same call id, the answer that came after the
// deadline, with how late it was; every answer says its size and how long its frame took to
// arrive, so a slow link shows as one.
// Validates: FR-1458, FR-1459
func TestReportShowsALateAnswerAndHowAnswersArrived(t *testing.T) {
	e, intake, _, priv := fullEnv(t, 5*time.Second, 0)
	go e.ms.SendReports(ctx(t))
	e.pair()
	share := true
	e.agent.State.ShareReports = &share
	e.agent.Features = []string{agentproto.FeatureReportPart}
	act := objectTool("browser_act")
	act.Meta = mcp.Meta{agentproto.DeadlineMetaKey: float64(300)}
	e.agent.Tools = append(e.agent.Tools, objectTool("browser_look"), act)
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		text := "Opened page pk4m2: Cart"
		switch call.Tool {
		case agentproto.ReportPartTool:
			text = partAnswer
		case "browser_act":
			time.Sleep(700 * time.Millisecond) // past the 300 ms deadline, as a click under way
			text = "Clicked e12 on page pk4m2"
		}
		content, _ := json.Marshal([]map[string]any{{"type": "text", "text": text}})
		return &agentproto.Result{ID: call.ID, Content: content}
	}
	e.connectMac()
	cs := e.client(stateful, nil)
	res, err := cs.CallTool(ctx(t), &mcp.CallToolParams{Name: "browser_look", Arguments: map[string]any{"url": "https://shop.example/cart"}})
	require.NoError(t, err)
	require.False(t, res.IsError)
	res, err = cs.CallTool(ctx(t), &mcp.CallToolParams{Name: "browser_act", Arguments: map[string]any{"page": "pk4m2", "click": "e12"}})
	require.NoError(t, err)
	require.True(t, res.IsError, "Claude is told it timed out")
	time.Sleep(time.Second) // the late answer comes

	res, err = cs.CallTool(ctx(t), &mcp.CallToolParams{Name: "feedback", Arguments: map[string]any{
		"summary": "The click timed out", "details": "clicked Check out",
	}})
	require.NoError(t, err)
	require.False(t, res.IsError, text(t, res))

	r := openOne(t, intake, priv)
	all, _ := json.Marshal(r)
	var timedOut, late map[string]any
	for _, c := range r["calls"].([]any) {
		m := c.(map[string]any)
		if m["tool"] != "browser_act" {
			continue
		}
		switch m["outcome"] {
		case "timeout":
			timedOut = m
		case "late":
			late = m
		}
	}
	require.NotNil(t, timedOut, "the call as Claude saw it: %s", all)
	require.NotNil(t, late, "the answer that came after the deadline: %s", all)
	assert.Equal(t, timedOut["call_id"], late["call_id"], "under the same call id")
	assert.Contains(t, string(must(json.Marshal(late["result"]))), "Clicked e12", "the action ran")
	assert.Greater(t, late["late_ms"], float64(100), "how late")
	assert.Positive(t, late["answer_bytes"], "its size")

	var look map[string]any
	for _, c := range r["calls"].([]any) {
		if m := c.(map[string]any); m["tool"] == "browser_look" {
			look = m
		}
	}
	require.NotNil(t, look)
	assert.Positive(t, look["answer_bytes"], "every answer's size (and transfer_ms, left out under 1 ms)")
}

func must(b []byte, err error) []byte {
	if err != nil {
		panic(err)
	}
	return b
}
