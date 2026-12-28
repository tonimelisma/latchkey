package browser

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

// issue is a file of fixtures/issues, where each issue's README.md says what must stay true and what may change.
func issue(t *testing.T, path string) string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join("../../../fixtures/issues", path))
	require.NoError(t, err)
	return string(data)
}

// A chat's message box was off while the chat offered answers to choose, and the AI wasn't told.
// Validates: FR-1703
func TestAChatBoxThatIsOffGetsNothingAndIsSaid(t *testing.T) {
	b := start(t, t.TempDir())
	s := site(t, map[string]string{"/": issue(t, "chat-box-switched-off/page.html")})
	for _, address := range []string{s.URL + "/", s.URL + "/?panel"} {
		page := ok(t, run(t, b, "browser_look", tools.Args{"url": address}))
		name := pageName(t, page)
		send := tools.Args{"action": "type", "page": name, "ref": ref(t, page, "Send a message"), "text": "It broke", "submit": true}

		assert.Contains(t, refused(t, run(t, b, "browser_act", send)), "turned off")
		now := ok(t, run(t, b, "browser_look", tools.Args{"page": name}))
		assert.NotContains(t, now, "Stray keys", "nothing was typed elsewhere")
		assert.NotContains(t, now, "It broke")

		ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "page": name, "ref": ref(t, page, "Something is broken")}))
		assert.Contains(t, ok(t, run(t, b, "browser_act", send)), "You: It broke", address)
	}
}
