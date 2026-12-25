package main

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/config"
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
