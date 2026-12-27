package agentproto

import (
	"fmt"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// Validates: FR-1723
func TestASignInIsNeverPrinted(t *testing.T) {
	l := Login{Site: "example.com", User: "sam", Password: "pretend-1234"}
	for _, f := range []string{"%v", "%+v", "%#v", "%s"} {
		assert.NotContains(t, fmt.Sprintf(f, l), "pretend", f)
		assert.NotContains(t, fmt.Sprintf(f, []Login{l}), "pretend", f)
	}
	_, err := Decode([]byte(`{"type":"logins","at":"2026-12-25T10:00:00Z","logins":[{"site":"a.example","password":98765432}]}`))
	require.Error(t, err)
	assert.NotContains(t, err.Error(), "98765432")
}
