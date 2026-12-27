package mcpserver

import (
	"context"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// Validates: FR-1381
func TestInstructionsAddSignInGuidanceOnlyWhenOffered(t *testing.T) {
	for _, tc := range []struct {
		name       string
		tools      map[string]*mcp.Tool
		wantSignIn bool
	}{
		{"none", map[string]*mcp.Tool{}, false},
		{"other tool", map[string]*mcp.Tool{"browser_look": {Name: "browser_look"}}, false},
		{"logins only", map[string]*mcp.Tool{"logins_fill": {Name: "logins_fill"}}, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			u := &userServer{tools: tc.tools}
			next := func(context.Context, string, mcp.Request) (mcp.Result, error) {
				return &mcp.InitializeResult{Instructions: instructions}, nil
			}
			h := u.tellTools(next)
			res, err := h(context.Background(), "initialize", nil)
			require.NoError(t, err)
			got := res.(*mcp.InitializeResult).Instructions
			assert.Equal(t, tc.wantSignIn, contains(got, signInInstructions))
			assert.Equal(t, tc.wantSignIn, contains(got, "logins_find"))
			assert.Equal(t, tc.wantSignIn, contains(got, "logins_fill"))

			discover := func(context.Context, string, mcp.Request) (mcp.Result, error) {
				return &mcp.DiscoverResult{Instructions: instructions}, nil
			}
			dres, err := u.tellTools(discover)(context.Background(), "discover", nil)
			require.NoError(t, err)
			d := dres.(*mcp.DiscoverResult)
			assert.Equal(t, got, d.Instructions)
		})
	}
}

func contains(s, sub string) bool {
	return len(sub) == 0 || len(s) >= len(sub) && func() bool {
		for i := 0; i+len(sub) <= len(s); i++ {
			if s[i:i+len(sub)] == sub {
				return true
			}
		}
		return false
	}()
}
