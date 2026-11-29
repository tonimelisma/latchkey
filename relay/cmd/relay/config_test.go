package main

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/reports"
)

func env(overrides map[string]string) func(string) string {
	base := map[string]string{
		"PUBLIC_URL": "https://relay.example.com",
		"DATA_DIR":   "/data",
		"SMTP_HOST":  "smtp.example.com",
		"SMTP_PORT":  "587",
		"SMTP_FROM":  "Latchkey <no-reply@example.com>",
	}
	for k, v := range overrides {
		base[k] = v
	}
	return func(k string) string { return base[k] }
}

// A personal relay needs no email server when it has a setup code (spec 009 FR-907, FR-908).
// Validates: FR-907, FR-908
func TestLoadConfigSetupCode(t *testing.T) {
	noMail := map[string]string{"SMTP_HOST": "", "SMTP_PORT": "", "SMTP_FROM": ""}
	_, err := loadConfig(env(noMail))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "SETUP_CODE", "neither an email server nor a setup code")

	noMail["SETUP_CODE"] = "K7PQ-M2XD-9RTA"
	c, err := loadConfig(env(noMail))
	require.NoError(t, err)
	assert.Equal(t, "K7PQ-M2XD-9RTA", c.SetupCode)
	assert.Empty(t, c.SMTPHost)

	_, err = loadConfig(env(map[string]string{"SMTP_HOST": "", "SMTP_PORT": "", "SMTP_FROM": "", "SETUP_CODE": "abc123"}))
	require.Error(t, err)
	assert.Contains(t, err.Error(), "12", "a short code could be guessed")

	_, err = loadConfig(env(map[string]string{"SMTP_FROM": "", "SETUP_CODE": "K7PQ-M2XD-9RTA"}))
	require.Error(t, err, "an email server half set up is still an error")
	assert.Contains(t, err.Error(), "SMTP_FROM")
}

// Validates: FR-080
func TestLoadConfig(t *testing.T) {
	c, err := loadConfig(env(map[string]string{"SMTP_USER": "u", "SMTP_PASSWORD": "p", "ACME_EMAIL": "a@example.com"}))
	require.NoError(t, err)
	assert.Equal(t, "https://relay.example.com", c.PublicURL.String())
	assert.Equal(t, "/data", c.DataDir)
	assert.Equal(t, 587, c.SMTPPort)
	assert.Equal(t, "u", c.SMTPUser)
	assert.Equal(t, "a@example.com", c.ACMEEmail)
	assert.Equal(t, 8080, c.Port, "default port")

	c, err = loadConfig(env(map[string]string{"PORT": "9000", "ALLOWED_EMAILS": " sam@example.com, ,b@example.com"}))
	require.NoError(t, err)
	assert.Equal(t, 9000, c.Port)
	assert.Equal(t, []string{"sam@example.com", "b@example.com"}, c.AllowedEmails)
	assert.Empty(t, c.TrustedProxies, "loopback only by default")
	assert.Equal(t, []string{"claude.ai"}, c.AllowedClientHosts.Strings(), "Claude's apps only by default")
	assert.Equal(t, "/data/relay.key", c.KeyFile, "next to the database by default")

	c, err = loadConfig(env(map[string]string{"ALLOWED_CLIENT_HOSTS": "claude.ai, Example.COM", "KEY_FILE": "/keys/relay.key"}))
	require.NoError(t, err)
	assert.Equal(t, []string{"claude.ai", "example.com"}, c.AllowedClientHosts.Strings())
	assert.Equal(t, "/keys/relay.key", c.KeyFile)
	c, err = loadConfig(env(map[string]string{"ALLOWED_CLIENT_HOSTS": "*"}))
	require.NoError(t, err)
	assert.Equal(t, []string{"*"}, c.AllowedClientHosts.Strings())

	c, err = loadConfig(env(map[string]string{"TRUSTED_PROXIES": "172.18.0.0/16, 192.0.2.7"}))
	require.NoError(t, err)
	assert.Equal(t, []string{"172.18.0.0/16", "192.0.2.7/32"}, c.TrustedProxies.Strings())
}

// The operator's details for the terms and the privacy policy (FR-193): all optional, but the
// name and the contact come together, and the contact is an email address.
//
// Validates: FR-193
func TestLoadConfigOperator(t *testing.T) {
	c, err := loadConfig(env(nil))
	require.NoError(t, err)
	assert.False(t, c.Operator.Published(), "a relay for oneself needs none of it")

	c, err = loadConfig(env(map[string]string{
		"OPERATOR_NAME": " A Person ", "OPERATOR_CONTACT": "privacy@example.org", "OPERATOR_LAW": "Ruritania",
		"OPERATOR_PROVIDERS": "Example Cloud (hosting)", "BACKUP_DAYS": "14",
	}))
	require.NoError(t, err)
	assert.True(t, c.Operator.Published())
	assert.Equal(t, "A Person", c.Operator.Name)
	assert.Equal(t, "privacy@example.org", c.Operator.Contact)
	assert.Equal(t, "Ruritania", c.Operator.Law)
	assert.Equal(t, "Example Cloud (hosting)", c.Operator.Providers)
	assert.Equal(t, 14, c.Operator.BackupDays)
}

// The relay refuses to start on any of these, and says which setting is wrong.
//
// Validates: FR-185
func TestLoadConfigRejects(t *testing.T) {
	cases := map[string]map[string]string{
		"operator name without contact": {"OPERATOR_NAME": "A Person"},
		"operator contact without name": {"OPERATOR_CONTACT": "privacy@example.org"},
		"operator contact not an email": {"OPERATOR_NAME": "A Person", "OPERATOR_CONTACT": "ask at the front desk"},
		"backup days not a number":      {"BACKUP_DAYS": "two weeks"},
		"backup days zero":              {"BACKUP_DAYS": "0"},
		"missing PUBLIC_URL":            {"PUBLIC_URL": ""},
		"relative PUBLIC_URL":           {"PUBLIC_URL": "relay.example.com"},
		"plain http public":             {"PUBLIC_URL": "http://relay.example.com"},
		"PUBLIC_URL with path":          {"PUBLIC_URL": "https://relay.example.com/x"},
		"missing DATA_DIR":              {"DATA_DIR": ""},
		"missing SMTP_HOST":             {"SMTP_HOST": ""},
		"bad SMTP_PORT":                 {"SMTP_PORT": "smtp"},
		"missing SMTP_FROM":             {"SMTP_FROM": ""},
		"user without password":         {"SMTP_USER": "u"},
		"password without user":         {"SMTP_PASSWORD": "p"},
		"bad PORT":                      {"PORT": "http"},
		"bad TRUSTED_PROXIES":           {"TRUSTED_PROXIES": "caddy"},
		"client host with URL":          {"ALLOWED_CLIENT_HOSTS": "https://claude.ai"},
		"client host wildcard":          {"ALLOWED_CLIENT_HOSTS": "*.claude.ai"},
		"star with a host":              {"ALLOWED_CLIENT_HOSTS": "*,claude.ai"},
		"only separators":               {"ALLOWED_CLIENT_HOSTS": " , "},
	}
	for name, o := range cases {
		t.Run(name, func(t *testing.T) {
			_, err := loadConfig(env(o))
			require.Error(t, err)
			if _, ok := o["ALLOWED_CLIENT_HOSTS"]; ok {
				assert.Contains(t, err.Error(), "ALLOWED_CLIENT_HOSTS", "it says why")
			}
		})
	}
}

// Spec 014 FR-1415, FR-1426: every relay, self-hosted too, forwards shared reports to Latchkey's
// developer by default, at latchkey-feedback.melisma.net, sealed to the developer's key; an
// operator may name another intake and key (a fork's developer), or block forwarding (FR-1415a).
// Validates: FR-1415, FR-1426
func TestLoadConfigReportsGoToLatchkeysDeveloperByDefault(t *testing.T) {
	c, err := loadConfig(env(nil))
	require.NoError(t, err)
	assert.Equal(t, "https://latchkey-feedback.melisma.net", c.ReportsIntakeURL)
	def, err := reports.PublicKey(reports.DefaultDeveloperKey())
	require.NoError(t, err)
	assert.Equal(t, def.Bytes(), c.ReportsKey.Bytes(), "the developer's key")
	assert.False(t, c.ReportsBlocked)

	pub, _, err := reports.GenerateKey()
	require.NoError(t, err)
	c, err = loadConfig(env(map[string]string{
		"REPORTS_INTAKE_URL": "https://intake.example.org", "REPORTS_DEVELOPER_KEY": pub, "REPORTS_BLOCK": "1",
	}))
	require.NoError(t, err)
	assert.Equal(t, "https://intake.example.org", c.ReportsIntakeURL)
	fork, err := reports.PublicKey(pub)
	require.NoError(t, err)
	assert.Equal(t, fork.Bytes(), c.ReportsKey.Bytes(), "a fork's developer's key")
	assert.True(t, c.ReportsBlocked)

	_, err = loadConfig(env(map[string]string{"REPORTS_INTAKE_URL": "http://intake.example.org"}))
	require.Error(t, err, "only an https intake")
}

// Every setting the relay reads is a row of the Settings table in docs/self-hosting.md, so each
// choice the guided setup makes (address, HTTPS, email, sign-up) is one an operator can find and
// change there.
// Validates: FR-913
func TestEverySettingIsDocumented(t *testing.T) {
	asked := map[string]bool{}
	base := env(map[string]string{"SMTP_USER": "u", "SMTP_PASSWORD": "p", "SETUP_CODE": "K7PQ-M2XD-9RTA"})
	_, err := loadConfig(func(k string) string { asked[k] = true; return base(k) })
	require.NoError(t, err)
	require.NotEmpty(t, asked)

	doc, err := os.ReadFile(filepath.Join("..", "..", "..", "docs", "self-hosting.md"))
	require.NoError(t, err)
	_, settings, ok := strings.Cut(string(doc), "\n## Settings\n")
	require.True(t, ok, "docs/self-hosting.md has a Settings section")
	settings, _, _ = strings.Cut(settings, "\n## ")
	var rows []string
	for line := range strings.SplitSeq(settings, "\n") {
		if strings.HasPrefix(line, "| `") {
			name, _, _ := strings.Cut(strings.TrimPrefix(line, "| "), " |")
			rows = append(rows, name)
		}
	}
	names := make([]string, 0, len(asked))
	for k := range asked {
		names = append(names, k)
	}
	sort.Strings(names)
	for _, k := range names {
		found := false
		for _, row := range rows {
			if strings.Contains(row, "`"+k+"`") {
				found = true
			}
		}
		assert.True(t, found, "%s has no row in docs/self-hosting.md's Settings table", k)
	}
}

func TestLoadConfigAllowsLoopbackHTTP(t *testing.T) {
	for _, u := range []string{"http://localhost:8080", "http://127.0.0.1:8080"} {
		_, err := loadConfig(env(map[string]string{"PUBLIC_URL": u}))
		require.NoError(t, err, u)
	}
}

func TestSMTPPasswordFromTheVault(t *testing.T) {
	asked := 0
	vault := func(_ context.Context, env, vaultEnv, secret string) (string, error) {
		asked++
		if env != "SMTP_PASSWORD" || vaultEnv != "LATCHKEY_KEYVAULT_HOSTS" || secret != "resend-api-key" {
			return "", fmt.Errorf("asked for %s %s/%s", env, vaultEnv, secret)
		}
		return "from-vault", nil
	}
	base := map[string]string{
		"PUBLIC_URL": "https://relay.example.com", "DATA_DIR": "/data", "SMTP_HOST": "smtp.example.com",
		"SMTP_PORT": "465", "SMTP_FROM": "Relay <r@example.com>", "SMTP_USER": "u",
	}
	getenv, err := withVaultSMTPPassword(context.Background(), env(base), vault)
	if err != nil {
		t.Fatal(err)
	}
	c, err := loadConfig(getenv)
	if err != nil || c.SMTPPassword != "from-vault" || c.SMTPUser != "u" || asked != 1 {
		t.Fatalf("password %q, asked %d, %v", c.SMTPPassword, asked, err)
	}

	// Set, or no user: the vault isn't asked.
	for _, extra := range []map[string]string{{"SMTP_PASSWORD": "p"}, {"SMTP_USER": ""}} {
		m := maps.Clone(base)
		maps.Copy(m, extra)
		if _, err := withVaultSMTPPassword(context.Background(), env(m), vault); err != nil || asked != 1 {
			t.Fatalf("%v: asked %d, %v", extra, asked, err)
		}
	}

	// The vault's error stops the relay.
	failing := func(context.Context, string, string, string) (string, error) { return "", errors.New("no vault") }
	if _, err := withVaultSMTPPassword(context.Background(), env(base), failing); err == nil {
		t.Fatal("started without the password")
	}
}
