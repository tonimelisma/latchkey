package mcpserver

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/reports"
)

// FR-1450: over the budget, the oldest calls' answers go first; the newest picture stays.
// Validates: FR-1450
func TestFitLeavesOutOldestFirstAndKeepsTheNewestPicture(t *testing.T) {
	big := strings.Repeat("x", 400_000)
	img := func(tag string) any {
		return []any{map[string]any{"type": "image", "mimeType": "image/jpeg", "data": tag + big}}
	}
	var calls []any
	for i := range 10 {
		calls = append(calls, map[string]any{"tool": "browser_look", "result": img(string(rune('a' + i)))})
	}
	calls = append(calls, map[string]any{"tool": "browser_act", "result": []any{map[string]any{"type": "text", "text": "clicked"}}})
	tree := map[string]any{"format": 3, "summary": "s", "calls": calls}
	b, _, err := fit(tree, 1_000_000, nil)
	require.NoError(t, err)
	assert.LessOrEqual(t, len(b), 1_000_000)
	var out struct {
		Calls   []reports.Call `json:"calls"`
		LeftOut []string       `json:"left_out"`
	}
	require.NoError(t, json.Unmarshal(b, &out))
	require.Len(t, out.Calls, 11, "every call stays listed")
	assert.Equal(t, "size", out.Calls[0].LeftOut, "the oldest answer went")
	assert.Contains(t, string(out.Calls[9].Result), "j"+big[:10], "the newest picture stays")
	assert.NotEmpty(t, out.Calls[10].Result, "the last call's small answer stays")
	assert.Contains(t, strings.Join(out.LeftOut, ";"), "the answer of an older call ×")
}

// FR-1448: a code passed under any name, or as a bare code, is found; a page name is not.
// Validates: FR-1448
func TestSecretsInFindsCodes(t *testing.T) {
	got := secretsIn([]reports.Call{
		{Arguments: json.RawMessage(`{"fill":"code","code":"ab12cd","page":"pk4m2"}`)},
		{Arguments: json.RawMessage(`{"action":"type","text":"482913"}`)},
		{Arguments: json.RawMessage(`{"port":"8080"}`)},
		{Arguments: json.RawMessage(`{"command":"ls -la"}`)},
	})
	assert.ElementsMatch(t, []string{"ab12cd", "482913"}, got)
}

// Security review 2026-11-25: a secret under an argument named like a structural field is still
// blanked; only a picture's data and the relay's own times and ids are left as they are; secrets
// in answers are found by their shape; names are replaced whatever their case.
// Validates: FR-1448
func TestScrubGoesByPlaceNotKeyName(t *testing.T) {
	tree := map[string]any{"id": "fb_482913", "calls": []any{map[string]any{
		"time": "2026-11-25T03:48:29.130Z", "call_id": "call_482913",
		"arguments": map[string]any{
			"id": "482913", "to": "482913", "access_token": "abcdefghijklmnopqrstu",
			"type": "image", "data": "482913",
		},
		"result": []any{
			map[string]any{"type": "image", "data": "AAA482913AAA"},
			map[string]any{"type": "text", "text": "id 482913 on SAMS-MACBOOK, mail Sam@Example.com"},
			map[string]any{"type": "text", "text": "AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMIK7MDENGbPxRfiCY\nAuthorization: Bearer abcdefghijklmnopqrstuvwxyz"},
		},
	}}}
	secrets := secretsIn([]reports.Call{{Arguments: json.RawMessage(`{"code":"482913","access_token":"abcdefghijklmnopqrstu","year":"2026"}`)}})
	assert.NotContains(t, secrets, "2026", "a year given as an argument isn't a code")
	sc := newScrubber(secrets, map[string]string{"sams-macbook": "machine 1", "sam@example.com": "(the account's email)"})
	b, _ := json.Marshal(scrubTree(tree, sc))
	out := string(b)
	assert.Contains(t, out, `"id":"(blanked)"`, "an argument named id")
	assert.Contains(t, out, `"to":"(blanked)"`)
	assert.Contains(t, out, `"access_token":"(blanked)"`)
	assert.Contains(t, out, `"data":"(blanked)"`, "an argument shaped like a picture isn't one")
	assert.Contains(t, out, "id (blanked) on machine 1, mail (the account's email)")
	assert.Contains(t, out, "AAA482913AAA", "a picture's bytes in an answer stay")
	assert.Contains(t, out, `"call_id":"call_482913"`)
	assert.NotContains(t, out, "wJalrXUtnFEMIK7MDENGbPxRfiCY", "a secret in an answer")
	assert.NotContains(t, out, "abcdefghijklmnopqrstuvwxyz", "a credential in an answer")
}

func TestPrivateNamesAreWholeWords(t *testing.T) {
	sc := newScrubber(nil, map[string]string{"root": "(private)", "/home/sam": "(private)"})
	assert.Equal(t, "(private) mounted rootfs at (private)/data", sc.text("root mounted rootfs at /home/sam/data"))
}

// Security review 2026-11-25: what a machine saw typed into a password or code field, and its
// private names, are used for blanking and never sent.
// Validates: FR-1448
func TestTakePrivate(t *testing.T) {
	secrets, private, cleaned := takePrivate(json.RawMessage(`{"private":["sams-mbp.local","sam"],"secrets":["typed-9x"],"pages":[{"name":"pk4m2","secrets":["hunter2x"]}],`+
		`"calls":[{"call_id":"call_A","result":[{"type":"text","text":"vault-value-41"}]},{"call_id":"call_B","result":[{"type":"text","text":"hosts"}]}]}`), []string{"call_A"})
	assert.NotContains(t, string(cleaned), "vault-value-41", "the machine's copy of an answer that read a secret store")
	assert.Contains(t, string(cleaned), "hosts", "another answer stays")
	assert.Equal(t, []string{"typed-9x", "hunter2x"}, secrets)
	assert.NotContains(t, string(cleaned), "typed-9x")
	assert.Equal(t, []string{"sams-mbp.local", "sam"}, private)
	assert.NotContains(t, string(cleaned), "hunter2x")
	assert.NotContains(t, string(cleaned), "sams-mbp")
}

// A report over a busy day spent most of its time scrubbing answers it then left out
// (2026-11-29): the oldest answers go before the report is scrubbed, by their sizes, and the
// newest picture stays.
// Validates: FR-1450, FR-1457
func TestOldAnswersGoBeforeScrubbing(t *testing.T) {
	text := func(s string) json.RawMessage {
		b, _ := json.Marshal([]map[string]any{{"type": "text", "text": s}})
		return b
	}
	img, _ := json.Marshal([]map[string]any{{"type": "image", "mimeType": "image/png", "data": strings.Repeat("A", 300_000)}})
	r := reports.Report{}
	for i := range 20 {
		r.Calls = append(r.Calls, reports.Call{Tool: "browser_look", Result: text(strings.Repeat("x", 100_000) + string(rune('a'+i)))})
	}
	r.Calls[15].Result = img
	n := leaveOutOldAnswers(&r, 900_000)
	assert.Positive(t, n)
	assert.Nil(t, r.Calls[0].Result, "the oldest answer went")
	assert.Equal(t, "size", r.Calls[0].LeftOut)
	assert.NotNil(t, r.Calls[15].Result, "the newest picture stays")
	assert.NotNil(t, r.Calls[19].Result, "the newest answer stays")
	size := 0
	for _, c := range r.Calls {
		size += len(c.Result)
	}
	assert.LessOrEqual(t, size, 900_000)
}
