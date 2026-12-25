package agent

import (
	"context"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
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

// The browser's tools are offered only where the setting is on and there is a browser.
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
	assert.Equal(t, []string{"browser_act", "browser_look", "latchkey_log"}, sortedKeys(a.toolsFor(on)))
	assert.NotContains(t, a.features(on), agentproto.FeatureLogins, "nowhere to keep sign-ins")
	a.Logins = logins.New(p.Logins)
	assert.Contains(t, a.features(on), agentproto.FeatureLogins)
	assert.NotContains(t, a.features(off), agentproto.FeatureLogins)
	a.Browser = nil
	assert.NotContains(t, a.features(on), agentproto.FeatureLogins, "an ordinary server is sent none")
	assert.Equal(t, []string{"latchkey_log"}, sortedKeys(a.toolsFor(on)))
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

// A container removed from the account while it was away is one the relay doesn't know: its list goes.
// A suspended account is still the owner's.
// Validates: FR-1724
func TestAContainerTheRelayDoesntKnowForgetsTheSignIns(t *testing.T) {
	for reason, kept := range map[string]bool{"authentication failed": false, agentproto.ReasonSuspended: true} {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			ws, err := websocket.Accept(w, r, &websocket.AcceptOptions{Subprotocols: []string{agentproto.Subprotocol}})
			if err == nil {
				_ = ws.Close(agentproto.CloseAuthFailed, reason)
			}
		}))
		t.Cleanup(srv.Close)
		p := config.PathsFor(t.TempDir(), "", "", "")
		log, err := activity.Open(activity.Files{Dir: p.Activity, Old: p.ActivityV0})
		require.NoError(t, err)
		key, err := devicekey.New()
		require.NoError(t, err)
		require.NoError(t, key.Save(p.Key))
		require.NoError(t, config.Save(p, config.Settings{Relay: srv.URL, DeviceID: "dev_x", Shell: config.Off, Files: config.FilesOff, Browser: config.On}))
		a := &Agent{Paths: p, Log: log, Logger: slog.New(slog.DiscardHandler), Shell: shell.New(p), Files: files.New(p), Logins: logins.New(p.Logins)}
		_, err = a.Logins.Replace(&agentproto.Logins{At: time.Now(), Logins: []agentproto.Login{{Site: "example.com", User: "sam", Password: "pretend-1234"}}})
		require.NoError(t, err)
		ctx, cancel := context.WithCancel(context.Background())
		done := make(chan error, 1)
		go func() { done <- a.Run(ctx) }()
		require.Eventually(t, func() bool { return len(log.Recent("connection", 10)) > 0 }, 10*time.Second, 10*time.Millisecond, "refused")
		cancel()
		require.NoError(t, <-done)
		held, err := a.Logins.Load()
		require.NoError(t, err)
		assert.Equal(t, kept, held != nil, reason)
	}
}
