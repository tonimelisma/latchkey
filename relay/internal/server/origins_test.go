package server

import (
	"net/http"
	"net/url"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// from sends one MCP request as a proxy on this machine does for a client at the address.
func (h *harness) from(address, access string) reply {
	h.t.Helper()
	hd := mcpHeaders(access)
	hd["X-Forwarded-For"] = address
	return h.do(nil, http.MethodPost, "/mcp", "application/json", `{"jsonrpc":"2.0","id":1,"method":"ping"}`, hd)
}

// The Owner limits who can connect: a valid token from any other address is refused in words, at
// once, and works again when the limit goes.
//
// Validates: FR-185a, FR-185b
func TestTheOwnerLimitsWhoCanConnect(t *testing.T) {
	h := newHarness(t, nil)
	o := h.owner("owner@example.com")
	other := h.owner("other@example.com")
	client := h.registerClient(claudeCallback)
	access, _ := o.approve(client, claudeCallback)
	others, _ := other.approve(client, claudeCallback)
	const anthropic, elsewhere, own = "160.79.106.35", "198.51.100.9", "203.0.113.7"
	save := func(v url.Values) reply {
		v.Set("csrf", o.csrf("/account"))
		return o.form("/account/origins", v)
	}
	assert.Equal(t, http.StatusOK, h.from(elsewhere, access).status, "any address until the Owner limits it")

	require.Equal(t, http.StatusSeeOther, save(url.Values{"who": {"only"}, "service": {"anthropic"}, "custom": {own}}).status)
	assert.Equal(t, http.StatusOK, h.from(anthropic, access).status)
	assert.Equal(t, http.StatusOK, h.from(own, access).status)
	r := h.from(elsewhere, access)
	assert.Equal(t, http.StatusForbidden, r.status)
	assert.Contains(t, r.body, "Who can connect")
	assert.Equal(t, http.StatusOK, h.from(elsewhere, others).status, "another account's limit is its own")
	page := o.get("/account").body
	assert.Contains(t, page, `value="anthropic" checked`)
	assert.NotContains(t, page, `value="openai" checked`)
	assert.Contains(t, page, own+"</textarea>")
	assert.Contains(t, page, "Who can connect changed")
	assert.Contains(t, page, "AI service refused")
	assert.NotContains(t, page, elsewhere, "the record names no address (FR-631)")

	for name, bad := range map[string]url.Values{
		"nothing chosen": {"who": {"only"}}, "not an address": {"who": {"only"}, "custom": {"example.com"}}, "no choice": {},
	} {
		assert.Equal(t, http.StatusBadRequest, save(bad).status, name)
		assert.Equal(t, http.StatusForbidden, h.from(elsewhere, access).status, "%s: the limit stays", name)
	}
	assert.Equal(t, http.StatusForbidden, o.form("/account/origins", url.Values{"who": {"any"}}).status, "no CSRF token")
	assert.Equal(t, http.StatusForbidden, h.from(elsewhere, access).status)

	require.NoError(t, h.db.SetAllowedOrigins(t.Context(), o.user.ID, "garbage"))
	assert.Equal(t, http.StatusInternalServerError, h.from(anthropic, access).status, "a setting that can't be read lets nobody in")
	assert.Contains(t, o.get("/account").body, "couldn’t be read")

	require.Equal(t, http.StatusSeeOther, save(url.Values{"who": {"any"}}).status)
	assert.Equal(t, http.StatusOK, h.from(elsewhere, access).status)
}
