package mcpserver

import (
	"encoding/json"
	"math/rand/v2"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/reports"
)

// Problem reports of 2026-11-29 held live credentials in the clear: a Google OAuth access token,
// a JWT, and the value `az keyvault secret show --query value` printed. Each is blanked now, and
// what is around it stays. The stand-ins below have the shapes, not real values.
// Validates: FR-1448
func TestBlankSecretsFindsTokensAndJWTs(t *testing.T) {
	google := "ya29.a0AfB_byC" + strings.Repeat("x9Q-_", 30)
	// Put together here, so no token-shaped text is in the repository for secret scanners.
	jwt := strings.Join([]string{"eyJ" + "hbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9", "eyJ" + "zdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkV4YW1wbGUifQ", "c2lnbmF0dXJlLXN0YW5kLWlu_x-y"}, ".")
	for name, tc := range map[string]struct{ in, gone, kept string }{
		"google token alone":   {in: google, gone: google},
		"google token in json": {in: `{"access_token_value":"` + google + `","expires_in":3599}`, gone: google, kept: "expires_in"},
		"google token in curl": {in: "curl -H 'X-Goog: " + google + "' https://www.example.com", gone: google, kept: "https://www.example.com"},
		"jwt alone":            {in: jwt, gone: "c2lnbmF0dXJl", kept: ""},
		"jwt in text":          {in: "the cookie was id=" + jwt + " and more", gone: "eyJzdWIi", kept: "and more"},
		"jwt in json":          {in: `{"id_token":"` + jwt + `"}`, gone: "eyJzdWIi"},
	} {
		got := blankSecrets(tc.in)
		assert.NotContains(t, got, tc.gone, name)
		assert.Contains(t, got, "(blanked)", name)
		assert.Contains(t, got, tc.kept, name)
	}
	assert.Equal(t, "eyJ is how JSON in base64 starts", blankSecrets("eyJ is how JSON in base64 starts"))
}

// The value a command that reads a secret store prints (az keyvault secret show --query value,
// 2026-11-29) has no shape of its own: the answer of such a call is blanked, and the value is
// blanked wherever else it is (a later command it was pasted into).
// Validates: FR-1448
func TestSecretCommandsOutputIsBlanked(t *testing.T) {
	value := "Zq8-stand-in-vault-value-41"
	answer := func(text string) json.RawMessage {
		b, _ := json.Marshal([]map[string]any{{"type": "text", "text": text}})
		return b
	}
	calls := []reports.Call{
		{
			Tool: "shell_run", CallID: "call_A", Arguments: json.RawMessage(`{"command":"az keyvault secret show --vault-name kv --name db --query value -o tsv"}`),
			Result: answer(value + "\n\nExit status 0"),
		},
		{Tool: "shell_run", Arguments: json.RawMessage(`{"command":"ls /etc"}`), Result: answer("hosts\npasswd")},
		{Tool: "shell_run", Arguments: json.RawMessage(`{"command":"psql \"password=` + value + `\" -c 'select 1'"}`), Result: answer("1")},
	}
	secrets, ids := blankSecretCommands(calls)
	assert.Contains(t, secrets, value, "the value is a secret everywhere in the report")
	assert.Equal(t, []string{"call_A"}, ids, "the machine's copy of that answer goes too")
	assert.NotContains(t, string(calls[0].Result), value, "the answer of the command that read it")
	assert.Contains(t, string(calls[0].Result), "(blanked: the output of a command that reads a secret)")
	assert.Contains(t, string(calls[1].Result), "hosts", "another command's answer stays")
	for _, cmd := range []string{
		"az keyvault secret show --id https://kv.vault.example/secrets/db",
		"gcloud secrets versions access latest --secret=db",
		"aws secretsmanager get-secret-value --secret-id db",
		"security find-generic-password -s svc -w",
		"op read op://vault/item/password",
		"vault kv get -field=password secret/db",
		"gcloud auth print-access-token",
		"az account get-access-token",
		"kubectl get secret db -o jsonpath='{.data.password}'",
		"gh auth token",
	} {
		assert.True(t, readsSecret(cmd), cmd)
	}
	for _, cmd := range []string{"az keyvault list", "ls secrets/", "gcloud secrets list", "security list-keychains"} {
		assert.False(t, readsSecret(cmd), cmd)
	}
}

// referenceSecretInText is secretInText as plain regexps over the whole text, as it was before
// the scan that runs them only where a match can start (2026-11-29): the scan finds exactly what
// they find.
var referenceSecretInText = []*regexp.Regexp{
	regexp.MustCompile(`(?i)((?:password|passwd|pwd|passphrase|token|secret|api[_-]?key|access[_-]?key|private[_-]?key|client[_-]?secret|authorization|cookie|session[_-]?id)["']?\s*[:=]\s*["']?)([^\s"'&,;<>]{4,})`),
	regexp.MustCompile(`(?i)(\b(?:bearer|basic)\s+)([A-Za-z0-9._~+/=-]{12,})`),
	regexp.MustCompile(`()\b((?:AKIA|ASIA)[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{30,}|xox[abpr]-[A-Za-z0-9-]{10,}|sk-[A-Za-z0-9_-]{20,})\b`),
	regexp.MustCompile(`()\b(ya29\.[0-9A-Za-z_-]{20,}|eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*)`),
	regexp.MustCompile(`()(-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----)`),
}

func referenceBlank(s string) string {
	for _, re := range referenceSecretInText {
		s = re.ReplaceAllString(s, "${1}(blanked)")
	}
	return s
}

// The scan gives what the regexps give over the whole text, on texts made of the pieces secrets
// are found by, in random order.
// Validates: FR-1448
func TestBlankSecretsMatchesTheRegexps(t *testing.T) {
	pieces := []string{
		"password", "Password", "PASSWD", "pwd", "passphrase", "token", "Token", "secret", "api_key", "api-key", "apikey",
		"access_key", "private-key", "client_secret", "Authorization", "cookie", "session_id", "sessionid",
		"=", ":", " = ", `"`, "'", " ", "\n", "\t", "&", ",", ";", "<", ">", "x", "ab", "hunter22", "s3cr3tvalue",
		"Bearer ", "basic ", "bearer", "abcdefghijklmnop", "AKIA", "ASIA", "ABCDEFGHIJKLMNOP", "ghp_", "gho_",
		strings.Repeat("A1b2", 9), "xoxb-", "sk-", "ya29.", "eyJ", "eyJhbGciOiJIUzI1NiJ9", ".", "_", "-", "é", "ſ", "K",
		"-----BEGIN RSA PRIVATE KEY-----", "-----END RSA PRIVATE KEY-----", "MIIE", "notapassword", "xpassword=",
	}
	rng := rand.New(rand.NewPCG(1, 2))
	for range 20_000 {
		var b strings.Builder
		for range rng.IntN(14) + 1 {
			b.WriteString(pieces[rng.IntN(len(pieces))])
		}
		s := b.String()
		require.Equal(t, referenceBlank(s), blankSecrets(s), "for %q", s)
	}
}

// feedback took 24 to 68 s in real use (2026-11-29): the key=value pattern ran at 0.2 to 2 MB/s
// over every text of the report, 50 s of a report over a busy day measured here. Page text with
// secret names in it is scanned at least five times as fast as the regexps over the whole text
// (measured ten times as fast, 52 ms against 470 ms a megabyte); against them, not a clock, as a
// loaded machine or the race detector slows both alike.
// Validates: FR-1457
func TestBlankSecretsIsFast(t *testing.T) {
	page := strings.Repeat("Account summary: balance shown, the session token: none; more text on the page. ", 200_000/80)
	start := time.Now()
	got := blankSecrets(page)
	took := time.Since(start)
	start = time.Now()
	want := referenceBlank(page)
	before := time.Since(start)
	assert.Equal(t, want, got)
	assert.Less(t, took*5, before, "the scan took %s, the regexps %s", took, before)
	assert.Contains(t, got, "token: (blanked)")
}

// A name's regexp runs only where foldKey finds the name: every text the case-insensitive regexp
// matches in also holds the name's foldKey, letters outside ASCII included.
// Validates: FR-1449
func TestFoldKeyFindsWhatTheRegexpFinds(t *testing.T) {
	for _, tc := range []struct{ name, text string }{
		{"Sam's MacBook Pro", "on SAM'S MACBOOK PRO now"},
		{"kiosk", "the KIOSK machine"},
		{"basement", "the BAſEMENT one"},
		{"Σοφία", "on σοφία's Mac"},
		{"Σοφία", "on ΣΟΦΊΑ's Mac"},
		{"Straße", "STRAẞE"},
	} {
		re := regexp.MustCompile(`(?i)` + regexp.QuoteMeta(tc.name))
		require.True(t, re.MatchString(tc.text), "the regexp finds %q in %q", tc.name, tc.text)
		assert.Contains(t, foldKey(tc.text), foldKey(tc.name), "%q in %q", tc.name, tc.text)
	}
	sc := newScrubber(nil, map[string]string{"Sam's MacBook Pro": "machine 1"})
	assert.Equal(t, "on machine 1 now", sc.text("on sam's macbook pro now"))
	assert.Equal(t, "nothing here", sc.text("nothing here"))
}

// Review of 2026-11-29: `az keyvault secret show` without --query prints JSON, whose value is on
// a line with a space ("value": "…"); that value is blanked wherever else it appears too.
// Validates: FR-1448
func TestASecretCommandsJSONValuesAreBlankedEverywhere(t *testing.T) {
	value := "Zq8-stand-in-vault-value-41"
	out, _ := json.Marshal([]map[string]any{{"type": "text", "text": "{\n  \"id\": \"https://kv.vault.example/secrets/db/1\",\n  \"value\": \"" + value + "\",\n  \"tags\": null\n}\n\nExit status 0"}})
	secrets, _ := blankSecretCommands([]reports.Call{{Tool: "shell_run", Arguments: json.RawMessage(`{"command":"az keyvault secret show --vault-name kv --name db"}`), Result: out}})
	assert.Contains(t, secrets, value)
}
