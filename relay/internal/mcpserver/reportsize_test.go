package mcpserver_test

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/mcpserver"
	"github.com/tonimelisma/latchkey/relay/internal/reportlog"
	"github.com/tonimelisma/latchkey/relay/internal/trace"
	"github.com/tonimelisma/latchkey/relay/reports"
)

// bigEnv is fullEnv with the trace store and the relay's log at hand.
func bigEnv(t *testing.T) (*env, *trace.Store, *lockedBuffer) {
	t.Helper()
	pub, _, err := reports.GenerateKey()
	require.NoError(t, err)
	pk, err := reports.PublicKey(pub)
	require.NoError(t, err)
	ts, err := trace.New(trace.Options{
		Dir: filepath.Join(t.TempDir(), "traces"), Key: bytes.Repeat([]byte{5}, 32),
		FreeSpace: func(string) (uint64, error) { return 100 << 30, nil },
	})
	require.NoError(t, err)
	srv := httptest.NewServer(&fakeIntake{})
	t.Cleanup(srv.Close)
	logs := &lockedBuffer{}
	ring := reportlog.New(nil)
	e := setupWith(t, mcpserver.Options{
		Traces: ts, RelayLog: ring,
		Logger:  slog.New(ring.Wrap(slog.NewTextHandler(logs, nil))),
		Reports: mcpserver.ReportsOptions{IntakeURL: srv.URL, DeveloperKey: pk, Client: srv.Client(), WorkBits: 4},
	})
	return e, ts, logs
}

// fillTrace writes a busy day of one Claude app's calls into the account's trace, shaped like
// the hosted relay's busiest day (59 MB, 2026-11-29): screenshots and image reads of about
// 400 KB, and page texts.
func fillTrace(t *testing.T, ts *trace.Store, userID, client string, now time.Time, images, texts int) {
	t.Helper()
	img := base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{0x89, 'P', 'N', 'G', 7}, 300_000/5))
	page := strings.Repeat("Account summary: balance shown, password: hunter22 field, more text. ", 40_000/70)
	n := images + texts
	for i := range n {
		at := now.Add(-time.Duration(n-i) * 7 * time.Second)
		var content []map[string]any
		tool := "browser_look"
		if i%(n/images+1) == 0 && images > 0 {
			images--
			tool = "files_read"
			content = []map[string]any{{"type": "text", "text": "Read /tmp/shot.png"}, {"type": "image", "data": img, "mimeType": "image/png"}}
		} else {
			content = []map[string]any{{"type": "text", "text": fmt.Sprintf("Opened page pk4m2 (%d)\n%s", i, page)}}
		}
		res, err := trace.Marshal(content)
		require.NoError(t, err)
		args, _ := json.Marshal(map[string]any{"page": "pk4m2", "url": "https://shop.example/cart"})
		ts.Append(userID, at, trace.Line{
			Machine: "Sam's MacBook Pro", Kind: trace.KindAction, Tool: tool, Arguments: args, Result: res,
			DurationMS: 300, CallID: agentproto.NewCallID(), Client: client,
		})
		if i%20 == 0 {
			ts.Append(userID, at, trace.Event("mac_connected", "app 0.9.1", "Sam's MacBook Pro"))
		}
	}
}

// bigPart is a machine's part at the size the relay asks for (3.5 MB): its own copy of many
// answers, a long log, and a page with its source, record and screenshot.
func bigPart(calls int) string {
	type call struct {
		CallID string          `json:"call_id"`
		Tool   string          `json:"tool"`
		Result json.RawMessage `json:"result"`
	}
	text := strings.Repeat("page text ", 1500)
	res, _ := json.Marshal([]map[string]any{{"type": "text", "text": text}})
	p := map[string]any{}
	var cs []call
	for range calls {
		cs = append(cs, call{CallID: agentproto.NewCallID(), Tool: "browser_look", Result: res})
	}
	p["calls"] = cs
	var log []map[string]any
	for i := range 3000 {
		log = append(log, map[string]any{"time": "2026-11-29T10:00:00Z", "category": "browser", "text": fmt.Sprintf("page pk4m2 step %d took 12 ms", i)})
	}
	p["log"] = log
	p["pages"] = []map[string]any{{
		"name": "pk4m2", "where": "own", "address": "https://shop.example/cart",
		"source":     strings.Repeat("<div class=row>cart line</div>", 600_000/30),
		"record":     []map[string]any{{"kind": "request", "address": "https://shop.example/api", "status": 200}},
		"screenshot": map[string]any{"data": base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{1}, 200_000))},
	}}
	b, _ := json.Marshal(p)
	return string(b)
}

// reportLine is the relay's "report built" line.
func reportLine(t *testing.T, logs *lockedBuffer) string {
	t.Helper()
	for l := range strings.SplitSeq(logs.String(), "\n") {
		if strings.Contains(l, `msg="report built"`) {
			return l
		}
	}
	t.Fatalf("no report built line in:\n%s", logs.String())
	return ""
}

// TestMeasureFeedbackOnABusyDay measures feedback on a day the size of the hosted relay's
// busiest (2026-11-29), by phase (FR-1457: about a second; 58 s before). It runs only when LATCHKEY_MEASURE=1, without the race
// detector, so its times mean something:
//
//	LATCHKEY_MEASURE=1 go test ./internal/mcpserver -run TestMeasureFeedbackOnABusyDay -v -count=1
func TestMeasureFeedbackOnABusyDay(t *testing.T) {
	if os.Getenv("LATCHKEY_MEASURE") != "1" {
		t.Skip("a measurement: LATCHKEY_MEASURE=1")
	}
	e, ts, logs := bigEnv(t)
	part := bigPart(120)
	sharingMac(t, e, 0, part)
	e.agent.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		text := "ok"
		if call.Tool == agentproto.ReportPartTool {
			text = part
		}
		content, _ := json.Marshal([]map[string]any{{"type": "text", "text": text}})
		return &agentproto.Result{ID: call.ID, Content: content}
	}
	app := e.namedClient(stateless, "Anthropic/ClaudeAI")
	fillTrace(t, ts, e.user.ID, "Anthropic/ClaudeAI", time.Now(), 100, 400)

	start := time.Now()
	long, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancel()
	res, err := app.CallTool(long, &mcp.CallToolParams{Name: "feedback", Arguments: map[string]any{
		"summary": "The page came up signed out", "details": "opened the dashboard",
	}})
	took := time.Since(start)
	require.NoError(t, err)
	require.False(t, res.IsError, text(t, res))
	t.Logf("feedback took %s\n%s", took, reportLine(t, logs))
}

// feedback took 24 to 68 s in real use and nothing said where (2026-11-29): each report ends in
// one line of the relay's log, for the account, with each phase's time and what it handled.
// Validates: FR-1460
func TestEachReportLogsItsPhases(t *testing.T) {
	e, _, logs := bigEnv(t)
	sharingMac(t, e, 0, partAnswer)
	cs := e.client(stateful, nil)
	for _, name := range []string{"browser_look", "logins_fill"} {
		_, err := cs.CallTool(ctx(t), &mcp.CallToolParams{Name: name, Arguments: map[string]any{"page": "pk4m2"}})
		require.NoError(t, err)
	}
	res, err := cs.CallTool(ctx(t), &mcp.CallToolParams{Name: "feedback", Arguments: map[string]any{
		"summary": "The page came up signed out", "details": "opened the dashboard",
	}})
	require.NoError(t, err)
	require.False(t, res.IsError, text(t, res))
	line := reportLine(t, logs)
	for _, want := range []string{
		"user=" + e.user.ID, "report=fb_", "total_ms=", "trace_ms=", "trace_lines=", "trace_bytes=", "calls=2",
		"relay_log_ms=", "parts_ms=", "answered=1", "part_bytes=", "trim_ms=", "tree_ms=", "scrub_ms=",
		"fit_ms=", "fit_marshals=", "bytes=", "seal_ms=", "queue_ms=",
	} {
		require.Contains(t, line, want)
	}
}
