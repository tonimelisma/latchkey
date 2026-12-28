package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/devicekey"
	"github.com/tonimelisma/latchkey/linux/internal/logins"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

func TestTheRelaysAddress(t *testing.T) {
	s := config.Settings{Relay: "https://a.example", DeviceID: "dev_1"}
	require.NoError(t, useRelay(&s, ""))
	require.NoError(t, useRelay(&s, "https://a.example/"))
	assert.Equal(t, "dev_1", s.DeviceID)
	require.Error(t, useRelay(&s, "http://a.example"))
	require.NoError(t, useRelay(&s, "https://b.example"))
	assert.Empty(t, s.DeviceID, "another relay: pair again")
}

// pairingRelay approves every pairing at once and counts them; asked is the last request.
func pairingRelay(t *testing.T) (url string, pairings *atomic.Int32, asked *atomic.Value) {
	t.Helper()
	pairings, asked = &atomic.Int32{}, &atomic.Value{}
	mux := http.NewServeMux()
	mux.HandleFunc("POST /pair/device", func(w http.ResponseWriter, r *http.Request) {
		var req map[string]any
		_ = json.NewDecoder(r.Body).Decode(&req)
		asked.Store(req)
		pairings.Add(1)
		_, _ = w.Write([]byte(`{"device_code":"c","user_code":"BCDF-GHJK","verification_uri":"https://relay.example/link","interval":1,"expires_in":60}`))
	})
	mux.HandleFunc("POST /pair/device/token", func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(`{"device_id":"dev_new","name":"homeserver"}`))
	})
	s := httptest.NewServer(mux)
	t.Cleanup(s.Close)
	return s.URL, pairings, asked
}

// A server paired without the browser was never approved to get the owner's passwords, so the browser
// takes a new approval, once.
// Validates: FR-1709, FR-1722
func TestTheBrowserTakesAnApprovalOfItsOwn(t *testing.T) {
	relay, pairings, asked := pairingRelay(t)
	p := config.PathsFor(t.TempDir(), "", "", "")
	s := config.Defaults()
	assert.Equal(t, config.Off, s.Browser, "a new server has no browser")
	same := func(s *config.Settings) error { s.Relay = relay; return nil }
	s, err := pair(context.Background(), p, same)
	require.NoError(t, err)
	assert.Equal(t, false, asked.Load().(map[string]any)["logins"])
	assert.False(t, s.TakesLogins)
	first, err := os.ReadFile(p.Key)
	require.NoError(t, err)
	_, err = pair(context.Background(), p, same)
	require.NoError(t, err)
	assert.EqualValues(t, 1, pairings.Load(), "paired already")

	turnOn(t, p)
	assert.Equal(t, true, asked.Load().(map[string]any)["logins"], "the relay's page says what the server gets")
	assert.EqualValues(t, 2, pairings.Load())
	saved, err := config.Load(p)
	require.NoError(t, err)
	assert.True(t, saved.TakesLogins)
	assert.Equal(t, config.On, saved.Browser)
	assert.Equal(t, config.On, saved.Shell, "the rest stays as it was")
	second, err := os.ReadFile(p.Key)
	require.NoError(t, err)
	assert.NotEqual(t, first, second)

	turnOn(t, p)
	assert.EqualValues(t, 2, pairings.Load(), "approved already")
}

// Turning the browser on looks at what the server has and runs nothing that could change it. It means most on
// a computer with no browser, such as the Debian server of test/run-tests.sh.
// Validates: FR-1713
func TestCheckingTheBrowserInstallsNothing(t *testing.T) {
	bin, ran := t.TempDir(), filepath.Join(t.TempDir(), "ran")
	for _, name := range []string{"sudo", "apt", "apt-get", "dpkg", "dnf", "snap", "curl"} {
		script := "#!/bin/sh\necho " + name + " \"$@\" >>'" + ran + "'\n"
		require.NoError(t, os.WriteFile(filepath.Join(bin, name), []byte(script), 0o755)) //nolint:gosec // a stand-in program
	}
	t.Setenv("PATH", bin)
	if err := checkBrowser(context.Background()); err != nil {
		t.Logf("no browser that works here: %v", err)
	}
	assert.NoFileExists(t, ran)
}

// An approval that never comes leaves the server paired as it was.
// Validates: FR-1709
func TestTheBrowserNotApprovedChangesNothing(t *testing.T) {
	refuses := httptest.NewServer(http.NotFoundHandler())
	t.Cleanup(refuses.Close)
	p := config.PathsFor(t.TempDir(), "", "", "")
	key, err := devicekey.New()
	require.NoError(t, err)
	require.NoError(t, key.Save(p.Key))
	s := config.Defaults()
	s.Relay, s.DeviceID = refuses.URL, "dev_1"
	require.NoError(t, config.Save(p, s))
	held := logins.New(p.Logins)
	_, err = held.Replace(&agentproto.Logins{At: time.Now(), Logins: []agentproto.Login{{Site: "example.com", Password: "pretend-1234"}}})
	require.NoError(t, err)
	require.NoError(t, os.MkdirAll(p.Browser, 0o700))
	require.Error(t, tryOn(p))
	list, err := held.Load()
	require.NoError(t, err)
	assert.NotNil(t, list)
	assert.DirExists(t, p.Browser)
	saved, err := config.Load(p)
	require.NoError(t, err)
	assert.Equal(t, "dev_1", saved.DeviceID)
	assert.Equal(t, config.Off, saved.Browser)
	_, err = devicekey.Load(p.Key)
	require.NoError(t, err)
}

// The approval can take minutes. What the owner changes meanwhile stays, and Claude isn't let back in.
// Validates: FR-1709, FR-1025
func TestAPauseDuringTheApprovalStays(t *testing.T) {
	p := config.PathsFor(t.TempDir(), "", "", "")
	relay := meanwhile(t, func() {
		assert.NoError(t, change(p, func(s *config.Settings) { s.Paused, s.Shell = true, config.Off }))
	})
	s := config.Defaults()
	s.Relay = relay
	require.NoError(t, config.Save(p, s))
	turnOn(t, p)
	saved, err := config.Load(p)
	require.NoError(t, err)
	assert.Equal(t, "dev_new", saved.DeviceID)
	assert.Equal(t, config.On, saved.Browser)
	assert.True(t, saved.Paused)
	assert.Equal(t, config.Off, saved.Shell)
}

// The service must not connect with the new pairing before the old one is gone.
// Validates: FR-1709
func TestTheServiceIsHeldWhileTheOldPairingIsRemoved(t *testing.T) {
	p := config.PathsFor(t.TempDir(), "", "", "")
	during := make(chan config.Settings, 1)
	mux := http.NewServeMux()
	mux.HandleFunc("POST /pair/device", func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(`{"device_code":"c","user_code":"BCDF-GHJK","verification_uri":"https://relay.example/link","interval":1,"expires_in":60}`))
	})
	mux.HandleFunc("POST /pair/device/token", func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(`{"device_id":"dev_new","name":"homeserver"}`))
	})
	mux.HandleFunc("GET /", func(w http.ResponseWriter, _ *http.Request) { // the goodbye for the old one
		s, err := config.Load(p)
		assert.NoError(t, err)
		during <- s
		w.WriteHeader(http.StatusNotFound)
	})
	relay := httptest.NewServer(mux)
	t.Cleanup(relay.Close)
	key, err := devicekey.New()
	require.NoError(t, err)
	require.NoError(t, key.Save(p.Key))
	s := config.Defaults()
	s.Relay, s.DeviceID = relay.URL, "dev_1"
	require.NoError(t, config.Save(p, s))
	require.NoError(t, tryOn(p))
	then := <-during
	assert.Equal(t, "dev_new", then.DeviceID)
	assert.Greater(t, time.Until(then.ConnectAfter), 10*time.Second)
	after, err := config.Load(p)
	require.NoError(t, err)
	assert.Zero(t, after.ConnectAfter, "also when the old one couldn't be removed")
}

// Settings that can't be saved leave the pairing there was, with its own key.
// Validates: FR-1709
func TestAnApprovalThatCantBeSavedKeepsTheOldKey(t *testing.T) {
	p := config.PathsFor(t.TempDir(), "", "", "")
	relay := meanwhile(t, func() { assert.NoError(t, os.Chmod(p.Config, 0o500)) }) //nolint:gosec // a folder
	t.Cleanup(func() { _ = os.Chmod(p.Config, 0o700) })                            //nolint:gosec // a folder
	key, err := devicekey.New()
	require.NoError(t, err)
	require.NoError(t, key.Save(p.Key))
	before, err := os.ReadFile(p.Key)
	require.NoError(t, err)
	s := config.Defaults()
	s.Relay, s.DeviceID = relay, "dev_1"
	require.NoError(t, config.Save(p, s))
	require.Error(t, tryOn(p))
	after, err := os.ReadFile(p.Key)
	require.NoError(t, err)
	assert.Equal(t, before, after)
}

// Turned off, the sign-ins go at once, also when the service doesn't run.
// Validates: FR-1729
func TestTurningTheBrowserOffDeletesTheSignIns(t *testing.T) {
	p := config.PathsFor(t.TempDir(), "", "", "")
	s := config.Defaults()
	s.Relay, s.DeviceID, s.Browser = "https://relay.example", "dev_1", config.On
	require.NoError(t, config.Save(p, s))
	held := logins.New(p.Logins)
	_, err := held.Replace(&agentproto.Logins{At: time.Now(), Logins: []agentproto.Login{{Site: "example.com", Password: "pretend-1234"}}})
	require.NoError(t, err)
	require.NoError(t, setBrowser(p, []string{config.Off}))
	list, err := held.Load()
	require.NoError(t, err)
	assert.Nil(t, list)
}

func turnOn(t *testing.T, p config.Paths) {
	t.Helper()
	require.NoError(t, tryOn(p))
}

func tryOn(p config.Paths) error {
	_, err := pair(context.Background(), p, browserOn)
	return err
}

// meanwhile is a relay that runs f after it gave the code and before it approves.
func meanwhile(t *testing.T, f func()) string {
	t.Helper()
	mux := http.NewServeMux()
	mux.HandleFunc("POST /pair/device", func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(`{"device_code":"c","user_code":"BCDF-GHJK","verification_uri":"https://relay.example/link","interval":1,"expires_in":60}`))
	})
	mux.HandleFunc("POST /pair/device/token", func(w http.ResponseWriter, _ *http.Request) {
		f()
		_, _ = w.Write([]byte(`{"device_id":"dev_new","name":"homeserver"}`))
	})
	s := httptest.NewServer(mux)
	t.Cleanup(s.Close)
	return s.URL
}
