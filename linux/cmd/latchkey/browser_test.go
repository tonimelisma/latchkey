package main

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/logins"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// The container is the browser and nothing else, however its settings were left.
// Validates: FR-1709
func TestTheContainerOffersOnlyTheBrowser(t *testing.T) {
	s := config.Defaults()
	assert.Equal(t, config.Off, s.Browser, "a server has no browser")
	browserOnly(&s, "")
	require.NoError(t, s.Validate())
	assert.Equal(t, config.Off, s.Shell)
	assert.Equal(t, config.FilesOff, s.Files)
	assert.Equal(t, config.On, s.Browser)
	assert.False(t, s.AutoUpdates(), "a new version is a new image")
	assert.Equal(t, "Browser", s.Name)
	browserOnly(&s, "Web")
	assert.Equal(t, "Web", s.Name)
	browserOnly(&s, "")
	assert.Equal(t, "Web", s.Name, "a name once given stays")
}

func TestTheRelaysAddress(t *testing.T) {
	s := config.Settings{Relay: "https://a.example", DeviceID: "dev_1"}
	require.NoError(t, useRelay(&s, ""))
	require.NoError(t, useRelay(&s, "https://a.example/"))
	assert.Equal(t, "dev_1", s.DeviceID)
	require.Error(t, useRelay(&s, "http://a.example"))
	require.NoError(t, useRelay(&s, "https://b.example"))
	assert.Empty(t, s.DeviceID, "another relay: pair again")
}

// A container that pairs again, with another relay or account, holds nothing of the one before.
// Validates: FR-1724
func TestPairingAgainForgetsTheSignIns(t *testing.T) {
	relay := httptest.NewServer(http.NotFoundHandler())
	t.Cleanup(relay.Close)
	p := config.PathsFor(t.TempDir(), "", "", "")
	require.NoError(t, os.MkdirAll(p.Browser, 0o700))
	held := logins.New(p.Logins)
	_, err := held.Replace(&agentproto.Logins{At: time.Now(), Logins: []agentproto.Login{{Site: "example.com", Password: "pretend-1234"}}})
	require.NoError(t, err)
	require.Error(t, pair(context.Background(), p, &config.Settings{Relay: relay.URL, Browser: config.On}))
	assert.NoFileExists(t, p.Logins)
	assert.NoDirExists(t, p.Browser, "nor the sites it was signed in to")
}
