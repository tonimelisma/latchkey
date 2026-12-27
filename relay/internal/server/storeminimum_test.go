package server

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/mcpserver"
	"github.com/tonimelisma/latchkey/relay/reports"
)

// claude connects a real MCP client for the owner, approved through the OAuth flow.
func (o *owner) claude() *mcp.ClientSession {
	o.h.t.Helper()
	client := o.h.registerClient(claudeCallback)
	access, _ := o.approve(client, claudeCallback)
	c := mcp.NewClient(&mcp.Implementation{Name: "claude-ai", Version: "1"}, nil)
	cs, err := c.Connect(tctx(o.h.t), &mcp.StreamableClientTransport{
		Endpoint: o.h.base + "/mcp", HTTPClient: &http.Client{Transport: bearerTransport{access}}, MaxRetries: -1,
	}, nil)
	require.NoError(o.h.t, err)
	o.h.t.Cleanup(func() { _ = cs.Close() })
	return cs
}

func waitForTool(t *testing.T, cs *mcp.ClientSession, name string) {
	t.Helper()
	require.Eventually(t, func() bool {
		res, err := cs.ListTools(tctx(t), nil)
		return err == nil && slices.ContainsFunc(res.Tools, func(x *mcp.Tool) bool { return x.Name == name })
	}, 5*time.Second, 20*time.Millisecond, "%s is listed", name)
}

// FR-023: a call's arguments and result go to the account's trace file and nowhere in the
// relay's database: the database's files (with its write-ahead log) never hold them.
//
// Validates: FR-023
func TestToolArgumentsAndResultsStayOutOfTheDatabase(t *testing.T) {
	const argument, result = "argument-marker-k3p9w", "result-marker-q7v2z"
	h := newHarness(t, nil)
	o := h.owner("owner@example.com")
	a := o.mac()
	a.Tools = append(a.Tools, &mcp.Tool{
		Name: "echo", InputSchema: map[string]any{"type": "object"},
		Meta: mcp.Meta{agentproto.DeadlineMetaKey: float64(5000)},
	})
	a.Handler = func(_ context.Context, call *agentproto.Call) *agentproto.Result {
		return &agentproto.Result{ID: call.ID, Content: []byte(`[{"type":"text","text":"` + result + `"}]`)}
	}
	h.dial(a)
	cs := o.claude()
	waitForTool(t, cs, "echo")
	res, err := cs.CallTool(tctx(t), &mcp.CallToolParams{Name: "echo", Arguments: map[string]any{"text": argument}})
	require.NoError(t, err)
	require.False(t, res.IsError)

	line := h.waitTrace(o.user.ID, tool("echo"))
	assert.Contains(t, string(line.Arguments), argument, "the trace holds the arguments")
	assert.Contains(t, string(line.Result), result, "and the result")
	audit, err := h.db.AuditForUser(context.Background(), o.user.ID, 1)
	require.NoError(t, err)
	require.Len(t, audit, 1, "the database holds the call's audit entry")

	files, err := filepath.Glob(h.dbPath + "*")
	require.NoError(t, err)
	var all strings.Builder
	for _, f := range files {
		b, err := os.ReadFile(f) //nolint:gosec // the test's own temporary database
		require.NoError(t, err)
		all.Write(b)
	}
	require.Contains(t, all.String(), "echo", "the files read are the database holding the audit entry")
	assert.NotContains(t, all.String(), argument)
	assert.NotContains(t, all.String(), result)
}

// FR-694: a problem report notifies no one: it reaches the intake, and the relay sends no
// email about it (the Mac protocol has no notice for reports either).
//
// Validates: FR-694
func TestAProblemReportNotifiesNobody(t *testing.T) {
	pub, _, err := reports.GenerateKey()
	require.NoError(t, err)
	pk, err := reports.PublicKey(pub)
	require.NoError(t, err)
	var received atomic.Int32
	intake := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		received.Add(1)
		w.WriteHeader(http.StatusAccepted)
	}))
	t.Cleanup(intake.Close)
	h := newHarness(t, func(o *Options) {
		o.Reports = mcpserver.ReportsOptions{IntakeURL: intake.URL, DeveloperKey: pk, Client: intake.Client(), WorkBits: 4}
	})
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	go h.relay.SendReports(ctx)

	o := h.owner("owner@example.com")
	a := o.mac()
	share := true
	a.State.ShareReports = &share
	h.dial(a)
	cs := o.claude()
	waitForTool(t, cs, "feedback")
	h.relay.DrainMail(context.Background())
	mailBefore := len(h.mail.Sent())

	res, err := cs.CallTool(tctx(t), &mcp.CallToolParams{Name: "feedback", Arguments: map[string]any{
		"summary": "A page didn't respond", "details": "browser_act click: same page",
	}})
	require.NoError(t, err)
	require.False(t, res.IsError)
	require.Eventually(t, func() bool { return received.Load() == 1 }, 10*time.Second, 20*time.Millisecond, "the report reached the intake")

	time.Sleep(200 * time.Millisecond)
	h.relay.DrainMail(context.Background())
	assert.Len(t, h.mail.Sent(), mailBefore, "no email about the report")
}
