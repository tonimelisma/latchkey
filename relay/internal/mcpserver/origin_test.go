package mcpserver_test

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// agentHeader sends a User-Agent, as Claude's apps do.
type agentHeader struct {
	next http.RoundTripper
	ua   string
}

func (a agentHeader) RoundTrip(r *http.Request) (*http.Response, error) {
	r = r.Clone(r.Context())
	r.Header.Set("User-Agent", a.ua)
	return a.next.RoundTrip(r)
}

// claude is a client of the protocol without sessions, with a Claude app's name, version and
// User-Agent.
func (e *env) claude(name, version, ua string) *mcp.ClientSession {
	e.t.Helper()
	c := mcp.NewClient(&mcp.Implementation{Name: name, Version: version}, nil)
	cs, err := c.Connect(ctx(e.t), &mcp.StreamableClientTransport{
		Endpoint:   e.srv.URL + "/mcp",
		HTTPClient: &http.Client{Transport: agentHeader{bearer{"token-" + e.user.ID}, ua}},
		MaxRetries: -1,
	}, &mcp.ClientSessionOptions{ProtocolVersion: stateless})
	require.NoError(e.t, err)
	e.t.Cleanup(func() { _ = cs.Close() })
	return cs
}

// Asked which chat was using a site (2026-12-10), nothing Latchkey kept
// could say: the app's name is the same for every chat. FR-637a: every tool asks Claude for
// `caller`; the relay takes it out of the arguments and gives it to the machine beside them.
// Validates: FR-637a
func TestEveryToolAsksWhoIsCalling(t *testing.T) {
	e := setup(t)
	e.pair()
	e.connectMac()
	cs := e.client(stateless, nil)
	res, err := cs.ListTools(ctx(t), nil)
	require.NoError(t, err)
	require.Greater(t, len(res.Tools), 1)
	for _, tool := range res.Tools {
		data, err := json.Marshal(tool.InputSchema)
		require.NoError(t, err)
		var schema struct {
			Properties map[string]struct{ Type, Description string }
			Required   []string
		}
		require.NoError(t, json.Unmarshal(data, &schema))
		p, ok := schema.Properties["caller"]
		if assert.True(t, ok, "%s has no caller", tool.Name) {
			assert.Equal(t, "string", p.Type)
			assert.Contains(t, p.Description, "which AI app you are", "so each app says which it is")
			assert.NotContains(t, tool.Description+string(data), "Claude", "%s: any AI service can connect", tool.Name)
		}
		assert.Contains(t, schema.Required, "caller", "%s: asked for in every call", tool.Name)
	}
}

// Validates: FR-637a, FR-637b
func TestACallSaysWhereItCameFrom(t *testing.T) {
	e, ts := setupTraced(t)
	e.pair()
	c := e.connectMac()
	cs := e.claude("claude-code", "2.1.330", "claude-code/2.1.330 (claude-desktop)")
	_, err := cs.CallTool(ctx(t), &mcp.CallToolParams{
		Name:      "battery_status",
		Arguments: map[string]any{"caller": " Claude Code on Work Mac:\u202e fix\nlogin ", "detail": "full"},
		Meta:      mcp.Meta{anthropicChat: "v1.chat-a", "claudecode/toolUseId": "toolu_01AbC"},
	})
	require.NoError(t, err)
	sent := <-c.Calls
	assert.JSONEq(t, `{"detail":"full"}`, string(sent.Arguments), "the machine's tool never sees caller")
	require.NotNil(t, sent.Origin)
	o := *sent.Origin
	assert.Equal(t, "Claude Code on Work Mac: fixlogin", o.Caller, "trimmed, no control or direction characters")
	assert.Regexp(t, `^[0-9a-f]{8}$`, o.Chat, "a hash, never the app's own id")
	assert.Equal(t, "toolu_01AbC", o.ToolUse)
	assert.Equal(t, "2.1.330", o.Version)
	assert.Equal(t, "claude-code/2.1.330 (claude-desktop)", o.UserAgent)
	assert.Contains(t, o.MetaKeys, anthropicChat, "the names of what the app sent, to learn what tells apps apart")
	data, _ := json.Marshal(o)
	assert.NotContains(t, string(data), "v1.chat-a")

	l := waitTraced(t, ts, e.user.ID)[0]
	require.NotNil(t, l.Origin, "the relay's trace keeps it too")
	assert.Equal(t, o, *l.Origin)
	assert.Contains(t, string(l.Arguments), `"caller"`, "FR-683: the arguments as Claude sent them")

	again := func(chat string) string {
		_, err := cs.CallTool(ctx(t), &mcp.CallToolParams{Name: "battery_status", Meta: mcp.Meta{anthropicChat: chat}})
		require.NoError(t, err)
		return (<-c.Calls).Origin.Chat
	}
	assert.Equal(t, o.Chat, again("v1.chat-a"), "the same chat has the same mark")
	assert.NotEqual(t, o.Chat, again("v1.chat-b"), "another chat of the same app has another")
}

// A chat that started before caller existed has the old tool list; its calls still run. What a
// client sends is bounded, and a caller that isn't text is dropped, not passed to the tool.
// Validates: FR-637a
func TestACallWithoutACallerStillRuns(t *testing.T) {
	e := setup(t)
	e.pair()
	c := e.connectMac()
	cs := e.client(stateful, nil)
	for _, args := range []map[string]any{{"detail": "full"}, {"detail": "full", "caller": 7}} {
		res, err := cs.CallTool(ctx(t), &mcp.CallToolParams{Name: "battery_status", Arguments: args})
		require.NoError(t, err)
		require.False(t, res.IsError)
		sent := <-c.Calls
		assert.JSONEq(t, `{"detail":"full"}`, string(sent.Arguments))
		require.NotNil(t, sent.Origin)
		assert.Empty(t, sent.Origin.Caller)
		assert.Regexp(t, `^[0-9a-f]{8}$`, sent.Origin.Chat, "a session is a chat too")
	}
	_, err := cs.CallTool(ctx(t), &mcp.CallToolParams{
		Name: "battery_status", Arguments: map[string]any{"caller": strings.Repeat("x", 5000)},
		Meta: mcp.Meta{"claudecode/toolUseId": strings.Repeat("y", 5000)},
	})
	require.NoError(t, err)
	sent := <-c.Calls
	assert.Len(t, sent.Origin.Caller, agentproto.MaxCaller)
	assert.LessOrEqual(t, len(sent.Origin.ToolUse), 128)
}

// The label can name the Owner's computer and what they were doing; a problem report leaves the
// Owner's hands and doesn't need it (Constitution VI).
// Validates: FR-637c
func TestAReportLeavesOutTheCaller(t *testing.T) {
	e, intake, _, priv := fullEnv(t, 5*time.Second, 0)
	go e.ms.SendReports(ctx(t))
	sharingMac(t, e, 0, partAnswer)
	app := e.claude("claude-code", "1", "claude-code/1 (secret-host)")
	for _, p := range []*mcp.CallToolParams{
		{Name: "browser_look", Arguments: map[string]any{"url": "https://shop.example/cart", "caller": "Claude Code on Samsbook: gift ideas"}},
		{Name: "logins_fill", Arguments: map[string]any{"page": "pk4m2", "field": "e2", "fill": "user", "caller": "Claude Code on Samsbook: gift ideas"}},
		{Name: "feedback", Arguments: map[string]any{"summary": "The page came up signed out", "caller": "Claude Code on Samsbook: gift ideas"}},
	} {
		res, err := app.CallTool(ctx(t), p)
		require.NoError(t, err)
		require.False(t, res.IsError)
	}
	all, _ := json.Marshal(openOne(t, intake, priv))
	assert.Contains(t, string(all), "shop.example", "the call is there")
	for _, private := range []string{"Samsbook", "gift", "secret-host", "caller"} {
		assert.NotContains(t, string(all), private)
	}
}
