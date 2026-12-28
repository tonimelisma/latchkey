package browser

import (
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"

	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

// A sign-in page asked for a passkey. With no screen nobody sees Chromium's window for it, which kept the keyboard: every
// key after it was refused, and focus emulation only made it look as if they arrived.
// Validates: FR-1760
func TestASiteThatAsksForAPasskeyLeavesTheKeyboard(t *testing.T) {
	b := start(t, t.TempDir())
	s := site(t, map[string]string{"/": issue(t, "passkey-prompt-kept-the-keyboard/page.html")})
	page := ok(t, run(t, b, "browser_look", tools.Args{"url": strings.Replace(s.URL, "127.0.0.1", "localhost", 1)})) // passkeys need a name
	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "click", "ref": ref(t, page, "Go")})), "asked")
	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "key", "ref": ref(t, page, "Name"), "keys": "Enter"})), "got Enter")
}

// The Mac takes keys as a list, and the relay shows the AI one tool for both.
// Validates: FR-1761
func TestKeysCanBeAList(t *testing.T) {
	b, page := opened(t, map[string]string{"/": issue(t, "keys-sent-as-a-list/page.html")})
	field := ref(t, page, "Name")
	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "key", "ref": field, "keys": []any{"a", " ", "b"}})), "Name (now: a b)")
	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "key", "ref": field, "keys": []any{"c d"}})), "Name (now: a bcd)")
	assert.Contains(t, ok(t, run(t, b, "browser_act", tools.Args{"action": "key", "ref": field, "keys": "e"})), "Name (now: a bcde)")
	assert.Contains(t, refused(t, run(t, b, "browser_act", tools.Args{"action": "key", "keys": []any{1.0}})), "keys must be")
}
