package mcpserver_test

import (
	"encoding/json"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// anthropicChat is the `_meta` key Claude's apps put on a call of the protocol without sessions
// to name the chat it belongs to (seen in claude.ai's calls; undocumented).
const anthropicChat = "com.anthropic/session"

// Problem reports of 2026-11-29: with the protocol without sessions, a report held the same
// app's calls of the last 2 hours, other chats' among them (a Messages search, cloud storage
// work, a parcel's tracking page in a report about Safari tabs). FR-1441a: when the app names
// its chat in the call's `_meta`, the report holds that chat's calls only, as with a session.
// Validates: FR-1441a
func TestReportTakesTheChatClaudesAppNames(t *testing.T) {
	e, intake, _, priv := fullEnv(t, 5*time.Second, 0)
	go e.ms.SendReports(ctx(t))
	sharingMac(t, e, 0, partAnswer)
	app := e.namedClient("Anthropic/ClaudeAI")
	call := func(chat, name string, args map[string]any) {
		res, err := app.CallTool(ctx(t), &mcp.CallToolParams{
			Name: name, Arguments: args, Meta: mcp.Meta{anthropicChat: chat},
		})
		require.NoError(t, err)
		require.False(t, res.IsError)
	}
	call("v1.chat-a", "browser_look", map[string]any{"url": "https://shop.example/cart"})
	call("v1.chat-b", "browser_look", map[string]any{"url": "https://parcels.example/track"})
	call("v1.chat-a", "logins_fill", map[string]any{"page": "pk4m2", "field": "e7", "fill": "code", "code": "482913", "press": "e9"})

	res, err := app.CallTool(ctx(t), &mcp.CallToolParams{
		Name: "feedback", Meta: mcp.Meta{anthropicChat: "v1.chat-a"},
		Arguments: map[string]any{"summary": "The page came up signed out"},
	})
	require.NoError(t, err)
	require.False(t, res.IsError, text(t, res))

	r := openOne(t, intake, priv)
	all, _ := json.Marshal(r)
	calls := r["calls"].([]any)
	require.Len(t, calls, 2, "chat a's two calls only: %s", all)
	assert.NotContains(t, string(all), "parcels.example", "another chat of the same app")
	assert.NotContains(t, string(all), "v1.chat-a", "the app's own id is kept only as a hash")
	ch := r["chat"].(map[string]any)
	assert.EqualValues(t, 1, ch["sessions"])
	assert.Contains(t, ch["how"], "named", "says the chat came from the app's own name for it")
}

// FR-1441b: an app that names no chat gets its calls of the last 2 hours as before, but a call
// that worked in a page other than the pages Claude says its chat used belongs to another chat
// and is left out.
// Validates: FR-1441b
func TestReportWithoutAChatLeavesOutOtherChatsPages(t *testing.T) {
	e, intake, _, priv := fullEnv(t, 5*time.Second, 0)
	go e.ms.SendReports(ctx(t))
	sharingMac(t, e, 0, partAnswer)
	app := e.namedClient("claude-code")
	call := func(name string, args map[string]any) {
		res, err := app.CallTool(ctx(t), &mcp.CallToolParams{Name: name, Arguments: args})
		require.NoError(t, err)
		require.False(t, res.IsError)
	}
	call("browser_look", map[string]any{"url": "https://shop.example/cart"})
	call("logins_fill", map[string]any{"page": "pq7rs", "field": "e2", "fill": "user"}) // another chat's page
	call("logins_fill", map[string]any{"page": "pk4m2", "field": "e7", "fill": "code", "code": "482913", "press": "e9"})

	res, err := app.CallTool(ctx(t), &mcp.CallToolParams{Name: "feedback", Arguments: map[string]any{
		"summary": "The page came up signed out", "pages": []any{"pk4m2"},
	}})
	require.NoError(t, err)
	require.False(t, res.IsError, text(t, res))

	r := openOne(t, intake, priv)
	all, _ := json.Marshal(r)
	calls := r["calls"].([]any)
	require.Len(t, calls, 2, "the page-less call and the chat's page, not page pq7rs: %s", all)
	assert.NotContains(t, string(all), "pq7rs")
	assert.Contains(t, r["chat"].(map[string]any)["how"], "pk4m2", "says which pages narrowed it")
}

// FR-1448 (2026-11-29): every script Claude ran was "(blanked)" in the reports, because `code`
// counted as a secret in every tool, though only logins_fill's is a code; the browser's is
// JavaScript and the most useful thing a report about a page can hold. A code-shaped literal
// inside a script is still blanked, and a command's option after "token" is no credential.
// Validates: FR-1448
func TestReportKeepsTheScriptButNotItsCodes(t *testing.T) {
	e, intake, _, priv := fullEnv(t, 5*time.Second, 0)
	go e.ms.SendReports(ctx(t))
	sharingMac(t, e, 0, partAnswer)
	chat := e.client(stateful, nil)
	call := func(name string, args map[string]any) {
		res, err := chat.CallTool(ctx(t), &mcp.CallToolParams{Name: name, Arguments: args})
		require.NoError(t, err)
		require.False(t, res.IsError)
	}
	script := `document.querySelector("#otp").value = "731906"; ` +
		`document.querySelector("#pw").value = 'Correct-Horse-9'; ` +
		`document.execCommand("insertText", false, "battery staple"); ` +
		`fetch("/x", {headers: {Authorization: "Bearer abcdefghijklmnop0123"}}); ` +
		`// gcloud auth print-access-token --impersonate-service-account=svc@example.iam`
	call("browser_act", map[string]any{"page": "pk4m2", "action": "script", "code": script})
	call("logins_fill", map[string]any{"page": "pk4m2", "field": "e7", "fill": "code", "code": "482913", "press": "e9"})

	res, err := chat.CallTool(ctx(t), &mcp.CallToolParams{Name: "feedback", Arguments: map[string]any{"summary": "x"}})
	require.NoError(t, err)
	require.False(t, res.IsError, text(t, res))

	all, _ := json.Marshal(openOne(t, intake, priv))
	s := string(all)
	assert.Contains(t, s, `document.querySelector(\"#otp\").value`, "the script itself")
	assert.Contains(t, s, "print-access-token --impersonate-service-account", "an option, not a token")
	assert.NotContains(t, s, "731906", "a code typed by a script")
	assert.NotContains(t, s, "Correct-Horse-9", "a password a script puts into a field")
	assert.NotContains(t, s, "battery staple", "text a script inserts")
	assert.NotContains(t, s, "abcdefghijklmnop0123", "a credential in a script")
	assert.NotContains(t, s, "482913", "logins_fill's code")
}
