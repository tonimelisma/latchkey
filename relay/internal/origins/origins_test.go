package origins

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

type answer func(*http.Request) (*http.Response, error)

func (a answer) RoundTrip(r *http.Request) (*http.Response, error) { return a(r) }

func rule(t *testing.T, ids []string, typed string) Rule {
	t.Helper()
	r, err := New(ids, typed)
	require.NoError(t, err)
	return r
}

// Validates: FR-185b, FR-185c
func TestWhoPasses(t *testing.T) {
	l := NewList(nil, nil)
	for name, c := range map[string]struct {
		rule    Rule
		address string
		want    bool
	}{
		"any":                         {Rule{}, "198.51.100.9", true},
		"any, address unknown":        {Rule{}, "", true},
		"template":                    {rule(t, []string{"anthropic"}, ""), "160.79.106.35", true},
		"template's second range":     {rule(t, []string{"anthropic"}, ""), "153.61.223.1", true},
		"outside the template":        {rule(t, []string{"anthropic"}, ""), "160.79.112.1", false},
		"the other template":          {rule(t, []string{"openai"}, ""), "160.79.106.35", false},
		"built-in list":               {rule(t, []string{"openai"}, ""), "9.129.4.4", true},
		"both":                        {rule(t, []string{"openai", "anthropic"}, ""), "160.79.106.35", true},
		"own address":                 {rule(t, nil, "203.0.113.7"), "203.0.113.7", true},
		"next to it":                  {rule(t, nil, "203.0.113.7"), "203.0.113.8", false},
		"own range":                   {rule(t, nil, "203.0.113.77/24"), "203.0.113.200", true},
		"template and own":            {rule(t, []string{"anthropic"}, "203.0.113.0/24"), "203.0.113.1", true},
		"IPv6 range":                  {rule(t, nil, "2001:db8:1::/48"), "2001:db8:1:2::3", true},
		"IPv4 written as IPv6":        {rule(t, nil, "203.0.113.7"), "::ffff:203.0.113.7", true},
		"limited, address unreadable": {rule(t, nil, "203.0.113.7"), "unknown", false},
	} {
		t.Run(name, func(t *testing.T) { assert.Equal(t, c.want, l.Allows(c.rule, c.address)) })
	}
}

// Validates: FR-185a
func TestWhatTheOwnerTypes(t *testing.T) {
	r := rule(t, []string{"openai", "nobody", "anthropic"}, " 203.0.113.7,\r\n203.0.113.99/24 2001:db8::1\n203.0.113.7")
	assert.Equal(t, []string{"anthropic", "openai"}, r.Services)
	assert.Equal(t, "203.0.113.7\n203.0.113.0/24\n2001:db8::1", r.CustomText())
	back, err := Parse(r.String())
	require.NoError(t, err)
	assert.Equal(t, r, back)
	any, err := Parse("")
	require.NoError(t, err)
	assert.False(t, any.Limited)

	for typed, want := range map[string]string{
		"":               "choose a service or type an address",
		"example.com":    "“example.com” isn't an IP address or range",
		"203.0.113.0/33": "isn't an IP address or range",
		"203.0.113.1-9":  "isn't an IP address or range",
		"fe80::1%en0":    "isn't an IP address or range",
		manyAddresses():  "at most 100",
	} {
		_, err := New(nil, typed)
		require.ErrorContains(t, err, want)
	}
	_, err = Parse("garbage")
	assert.Error(t, err, "a stored value that can't be read never means any")
}

func manyAddresses() string {
	var b strings.Builder
	for i := range MaxCustom + 1 {
		fmt.Fprintf(&b, "198.51.100.%d ", i)
	}
	return b.String()
}

// Validates: FR-185c
func TestAFetchedListIsUsedAndKept(t *testing.T) {
	now := time.Date(2026, 12, 26, 12, 0, 0, 0, time.UTC)
	body, fail, asked := `{"prefixes":[{"ipv4Prefix":"198.51.100.0/28"},{"ipv6Prefix":"2001:db8:5::/48"}]}`, false, 0
	l := NewList(&http.Client{Transport: answer(func(r *http.Request) (*http.Response, error) {
		asked++
		assert.Equal(t, "https://openai.com/chatgpt-connectors.json", r.URL.String())
		if fail {
			return nil, errors.New("no network")
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body))}, nil
	})}, func() time.Time { return now })
	openai, anthropic := rule(t, []string{"openai"}, ""), rule(t, []string{"anthropic"}, "")
	ctx := context.Background()

	require.NoError(t, l.Refresh(ctx, []Rule{{}, anthropic}))
	assert.Zero(t, asked, "a list nobody uses is not fetched")
	require.NoError(t, l.Refresh(ctx, []Rule{openai}))
	assert.True(t, l.Allows(openai, "198.51.100.5"))
	assert.True(t, l.Allows(openai, "2001:db8:5::1"))
	assert.False(t, l.Allows(openai, "9.129.4.4"), "the new list replaces the built-in one")
	require.NoError(t, l.Refresh(ctx, []Rule{openai}))
	assert.Equal(t, 1, asked, "not again so soon")

	for name, bad := range map[string]string{
		"empty": `{"prefixes":[]}`, "a web page": `<html>`, "everyone": `{"prefixes":[{"ipv4Prefix":"0.0.0.0/0"}]}`,
		"nonsense": `{"prefixes":[{"ipv4Prefix":"x"}]}`,
	} {
		now, body = now.Add(refreshAfter), bad
		require.Error(t, l.Refresh(ctx, []Rule{openai}), name)
		assert.True(t, l.Allows(openai, "198.51.100.5"), "%s: the last good list stays", name)
		assert.False(t, l.Allows(openai, "192.0.2.1"), name)
	}
	fail = true
	require.ErrorContains(t, l.Refresh(ctx, []Rule{openai}), "OpenAI's addresses")
	assert.True(t, l.Allows(openai, "198.51.100.5"))
}
