package agent

import (
	"context"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/activity"
	"github.com/tonimelisma/latchkey/linux/internal/browser"
	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/devicekey"
	"github.com/tonimelisma/latchkey/linux/internal/files"
	"github.com/tonimelisma/latchkey/linux/internal/logins"
	"github.com/tonimelisma/latchkey/linux/internal/shell"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// The browser's tools are offered, and sign-ins asked for, only while the setting is on.
// Validates: FR-1709
func TestTheBrowserIsOfferedOnlyWhereItIsOn(t *testing.T) {
	p := config.PathsFor(t.TempDir(), "", "", "")
	log, err := activity.Open(activity.Files{Dir: p.Activity, Old: p.ActivityV0})
	require.NoError(t, err)
	sh := shell.New(p)
	t.Cleanup(sh.Close)
	a := &Agent{Paths: p, Log: log, Shell: sh, Files: files.New(p), Browser: browser.New(browser.Options{Profile: p.Browser})}
	off := config.Settings{Shell: config.Off, Files: config.FilesOff, Browser: config.Off}
	on := off
	on.Browser = config.On
	assert.Equal(t, []string{"latchkey_log"}, sortedKeys(a.toolsFor(off)))
	assert.Equal(t, []string{"browser_act", "browser_check", "browser_look", "latchkey_log"}, sortedKeys(a.toolsFor(on)))
	assert.NotContains(t, a.features(on), agentproto.FeatureLogins, "nowhere to keep sign-ins")
	a.Logins = logins.New(p.Logins)
	assert.Contains(t, a.features(on), agentproto.FeatureLogins)
	assert.NotContains(t, a.features(off), agentproto.FeatureLogins)
}

// The Mac's list replaces the one held, and neither it nor its sites reach the log.
// Validates: FR-1723, FR-1724
func TestTheMacsSignInsAreKeptAndNotLogged(t *testing.T) {
	p := config.PathsFor(t.TempDir(), "", "", "")
	log, err := activity.Open(activity.Files{Dir: p.Activity, Old: p.ActivityV0})
	require.NoError(t, err)
	a := &Agent{Paths: p, Log: log, Logger: slog.New(slog.DiscardHandler), Logins: logins.New(p.Logins)}
	at := time.Date(2026, 12, 25, 10, 0, 0, 0, time.UTC)
	a.takeLogins(&agentproto.Logins{At: at, Logins: []agentproto.Login{{Site: "secret.example", User: "sam", Password: "pretend-1234"}}})
	held, err := a.Logins.Load()
	require.NoError(t, err)
	require.Len(t, held.Logins, 1)
	files, err := os.ReadDir(p.Activity)
	require.NoError(t, err)
	require.NotEmpty(t, files)
	for _, f := range files {
		data, err := os.ReadFile(p.Activity + "/" + f.Name())
		require.NoError(t, err)
		assert.NotContains(t, string(data), "secret.example")
		assert.NotContains(t, string(data), "pretend-1234")
	}
	a.takeLogins(&agentproto.Logins{At: at.Add(time.Minute), Logins: []agentproto.Login{}})
	held, err = a.Logins.Load()
	require.NoError(t, err)
	assert.Empty(t, held.Logins)
}

// A server removed from the account while it was away is one the relay doesn't know: its list goes.
// A suspended account is still the owner's.
// Validates: FR-1724
func TestAServerTheRelayDoesntKnowForgetsTheSignIns(t *testing.T) {
	for reason, kept := range map[string]bool{"authentication failed": false, agentproto.ReasonSuspended: true} {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			ws, err := websocket.Accept(w, r, &websocket.AcceptOptions{Subprotocols: []string{agentproto.Subprotocol}})
			if err == nil {
				_ = ws.Close(agentproto.CloseAuthFailed, reason)
			}
		}))
		t.Cleanup(srv.Close)
		a := pairedAgent(t, config.Settings{Relay: srv.URL, DeviceID: "dev_x", Shell: config.Off, Files: config.FilesOff, Browser: config.On})
		ctx, cancel := context.WithCancel(context.Background())
		done := make(chan error, 1)
		go func() { done <- a.Run(ctx) }()
		require.Eventually(t, func() bool { return len(a.Log.Recent("connection", 10)) > 0 }, 10*time.Second, 10*time.Millisecond, "refused")
		cancel()
		require.NoError(t, <-done)
		held, err := a.Logins.Load()
		require.NoError(t, err)
		assert.Equal(t, kept, held != nil, reason)
	}
}

// closingRelay ends every connection with the code that before gives.
func closingRelay(t *testing.T, before func() websocket.StatusCode) string {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ws, err := websocket.Accept(w, r, &websocket.AcceptOptions{Subprotocols: []string{agentproto.Subprotocol}})
		if err == nil {
			_ = ws.Close(before(), "")
		}
	}))
	t.Cleanup(srv.Close)
	return srv.URL
}

func pairedAgent(t *testing.T, s config.Settings) *Agent {
	t.Helper()
	p := config.PathsFor(t.TempDir(), "", "", "")
	log, err := activity.Open(activity.Files{Dir: p.Activity, Old: p.ActivityV0})
	require.NoError(t, err)
	key, err := devicekey.New()
	require.NoError(t, err)
	require.NoError(t, key.Save(p.Key))
	require.NoError(t, config.Save(p, s))
	a := &Agent{Paths: p, Log: log, Logger: slog.New(slog.DiscardHandler), Shell: shell.New(p), Files: files.New(p), Logins: logins.New(p.Logins)}
	on := s
	on.Browser = config.On
	require.NoError(t, a.prepareBrowser(on)) // as when this pairing first connected
	_, err = a.Logins.Replace(&agentproto.Logins{At: time.Now(), Logins: []agentproto.Login{{Site: "example.com", User: "sam", Password: "pretend-1234"}}})
	require.NoError(t, err)
	return a
}

// With the browser off the server holds no sign-ins, whenever and however it was turned off.
// Validates: FR-1729
func TestWithTheBrowserOffTheSignInsGo(t *testing.T) {
	for browser, kept := range map[string]bool{config.On: true, config.Off: false} {
		tried := make(chan struct{}, 10)
		url := closingRelay(t, func() websocket.StatusCode {
			tried <- struct{}{}
			return websocket.StatusGoingAway
		})
		a := pairedAgent(t, config.Settings{Relay: url, DeviceID: "dev_x", Shell: config.Off, Files: config.FilesOff, Browser: browser})
		ctx, cancel := context.WithCancel(context.Background())
		done := make(chan error, 1)
		go func() { done <- a.Run(ctx) }()
		<-tried
		cancel()
		require.NoError(t, <-done)
		held, err := a.Logins.Load()
		require.NoError(t, err)
		assert.Equal(t, kept, held != nil, browser)
	}
}

// The browser turned on or off takes a new hello, which is what asks for sign-ins or stops them.
// Validates: FR-1729
func TestTheBrowserSwitchedConnectsAgain(t *testing.T) {
	s := config.Settings{Relay: "https://relay.example", DeviceID: "dev_x", Shell: config.Off, Files: config.FilesOff, Browser: config.On}
	a := pairedAgent(t, s)
	a.SettingsEvery = 5 * time.Millisecond
	a.settings = s
	s.Browser = config.Off
	require.NoError(t, config.Save(a.Paths, s))
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	require.ErrorIs(t, a.watchSettings(ctx, nil), errReconnect)
}

// When a new pairing takes the place of the old one, the relay's word that the old one is gone must not
// cost the new one its key.
// Validates: FR-1709
func TestAPairingReplacedKeepsTheNewKey(t *testing.T) {
	var a *Agent
	ended := make(chan struct{}, 10)
	s := config.Settings{DeviceID: "dev_old", Shell: config.Off, Files: config.FilesOff, Browser: config.On}
	first := true
	s.Relay = closingRelay(t, func() websocket.StatusCode {
		defer func() { ended <- struct{}{} }()
		if !first {
			return websocket.StatusGoingAway
		}
		first = false
		next := s
		next.DeviceID = "dev_new"
		_ = config.Save(a.Paths, next)
		return agentproto.CloseRevoked
	})
	a = pairedAgent(t, s)
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- a.Run(ctx) }()
	<-ended
	select {
	case <-ended:
	case <-time.After(3 * time.Second):
		t.Error("it didn't connect again at once")
	}
	cancel()
	require.NoError(t, <-done)
	_, err := devicekey.Load(a.Paths.Key)
	require.NoError(t, err)
}

// While the old pairing is removed the new one waits, or the relay would call it "homeserver 2"; a removal that was
// cut short doesn't keep it away.
// Validates: FR-1709
func TestANewPairingWaitsForTheOldOneToGo(t *testing.T) {
	tried := make(chan struct{}, 100)
	url := closingRelay(t, func() websocket.StatusCode {
		tried <- struct{}{}
		return websocket.StatusGoingAway
	})
	s := config.Settings{Relay: url, DeviceID: "dev_new", Shell: config.Off, Files: config.FilesOff, ConnectAfter: time.Now().Add(20 * time.Second)}
	a := pairedAgent(t, s)
	a.SettingsEvery = 10 * time.Millisecond
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- a.Run(ctx) }()
	select {
	case <-tried:
		t.Error("it connected while the old pairing was there")
	case <-time.After(500 * time.Millisecond):
	}
	s.ConnectAfter = time.Now().Add(300 * time.Millisecond)
	require.NoError(t, config.Save(a.Paths, s))
	select {
	case <-tried:
	case <-time.After(3 * time.Second):
		t.Error("it never connected")
	}
	cancel()
	require.NoError(t, <-done)
}

// A server that pairs again, with another relay or account, holds nothing of the one before, whatever
// arrived while it waited for the approval.
// Validates: FR-1724
func TestANewPairingStartsWithNothingOfTheOld(t *testing.T) {
	tried := make(chan struct{}, 10)
	url := closingRelay(t, func() websocket.StatusCode {
		tried <- struct{}{}
		return websocket.StatusGoingAway
	})
	a := pairedAgent(t, config.Settings{Relay: url, DeviceID: "dev_new", Shell: config.Off, Files: config.FilesOff, Browser: config.On})
	cookies := filepath.Join(a.Paths.Browser, "latchkey-sessions.json")
	require.NoError(t, os.MkdirAll(a.Paths.Browser, 0o700))
	require.NoError(t, os.WriteFile(cookies, []byte("[]"), 0o600))
	require.NoError(t, os.WriteFile(filepath.Join(a.Paths.Browser, "latchkey-pairing"), []byte("dev_old"), 0o600))
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- a.Run(ctx) }()
	<-tried
	cancel()
	require.NoError(t, <-done)
	held, err := a.Logins.Load()
	require.NoError(t, err)
	assert.Nil(t, held)
	assert.NoFileExists(t, cookies, "nor the sites it was signed in to")
}

// A wait of minutes ends when the owner pairs anew or switches the browser.
// Validates: FR-1709, FR-1729
func TestAChangeEndsALongWait(t *testing.T) {
	tried := make(chan struct{}, 10)
	url := closingRelay(t, func() websocket.StatusCode {
		tried <- struct{}{}
		return agentproto.CloseAuthFailed // waits 5 minutes
	})
	s := config.Settings{Relay: url, DeviceID: "dev_x", Shell: config.Off, Files: config.FilesOff, Browser: config.Off}
	a := pairedAgent(t, s)
	a.SettingsEvery = 10 * time.Millisecond
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- a.Run(ctx) }()
	<-tried
	require.Eventually(t, func() bool { return len(a.Log.Recent("connection", 10)) > 0 }, 5*time.Second, 5*time.Millisecond)
	s.DeviceID = "dev_new"
	require.NoError(t, config.Save(a.Paths, s))
	select {
	case <-tried:
	case <-time.After(3 * time.Second):
		t.Error("it went on waiting")
	}
	cancel()
	require.NoError(t, <-done)
}
