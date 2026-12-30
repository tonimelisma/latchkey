package update_test

import (
	"context"
	"crypto/ed25519"
	"os"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/update"
)

// auto is the updater's loop with short times, and what it reported.
type auto struct {
	update.Auto
	busy    atomic.Bool
	stops   atomic.Bool // a command runs, which only a version that takes over leaves running
	takes   atomic.Bool // the new version takes over
	off     atomic.Bool
	waiting chan string
	failed  chan error
}

func newAuto(u *update.Updater) *auto {
	a := &auto{waiting: make(chan string, 100), failed: make(chan error, 100)}
	a.Auto = update.Auto{
		Every: 5 * time.Millisecond, MaxWait: time.Minute, Poll: time.Millisecond,
		Updater: func() *update.Updater {
			if a.off.Load() {
				return nil
			}
			return u
		},
		Busy:      a.busy.Load,
		Stops:     func() bool { return a.stops.Load() || a.busy.Load() },
		TakesOver: a.takes.Load,
		Waiting:   func(v string) { a.waiting <- v },
		Failed:    func(err error) { a.failed <- err },
	}
	return a
}

// start runs the loop until the test ends; the channel gets the version it installed.
func (a *auto) start(t *testing.T) <-chan string {
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	done := make(chan string, 1)
	go func() {
		v, _ := a.Run(ctx)
		done <- v
	}()
	return done
}

func within[T any](t *testing.T, c <-chan T, what string) T {
	t.Helper()
	select {
	case v := <-c:
		return v
	case <-time.After(10 * time.Second):
		require.Fail(t, "nothing within 10 seconds", what)
		panic("unreachable")
	}
}

func read(t *testing.T, path string) string {
	t.Helper()
	data, err := os.ReadFile(path)
	require.NoError(t, err)
	return string(data)
}

func publish(g *fakeGitHub, priv ed25519.PrivateKey) {
	g.release("linux-0.2.0", []byte("new program"), priv)
}

// Validates: FR-1026
func TestServersCheckEveryFiveMinutes(t *testing.T) {
	assert.Equal(t, 5*time.Minute, update.CheckEvery)
}

// Validates: FR-1026
func TestAnIdleServerUpdatesByItself(t *testing.T) {
	u, g, priv, program := setup(t, "0.1.0")
	publish(g, priv)
	a := newAuto(u)
	assert.Equal(t, "0.2.0", within(t, a.start(t), "the update"))
	assert.Equal(t, "new program", read(t, program))
	assert.Empty(t, a.waiting)
}

// Validates: FR-1061
func TestAnUpdateWaitsForRunningCommands(t *testing.T) {
	u, g, priv, program := setup(t, "0.1.0")
	publish(g, priv)
	a := newAuto(u)
	a.busy.Store(true)
	done := a.start(t)
	assert.Equal(t, "0.2.0", within(t, a.waiting, "that it waits"))
	select {
	case v := <-done:
		require.Fail(t, "it updated under a running command", v)
	case <-time.After(100 * time.Millisecond):
	}
	assert.Equal(t, "old program", read(t, program))
	assert.Empty(t, a.waiting, "a wait is told once")
	a.busy.Store(false)
	assert.Equal(t, "0.2.0", within(t, done, "the update"))
}

// Validates: FR-1061, FR-1083
func TestAnUpdateWaitsForCommandsOnlyWhenTheyWouldStop(t *testing.T) {
	for name, takes := range map[string]bool{"takes over": true, "doesn't": false} {
		t.Run(name, func(t *testing.T) {
			u, g, priv, program := setup(t, "0.1.0")
			publish(g, priv)
			a := newAuto(u)
			a.takes.Store(takes)
			a.stops.Store(true)
			done := a.start(t)
			if !takes {
				require.Eventually(t, func() bool { return read(t, program) == "new program" }, 10*time.Second, time.Millisecond)
				select {
				case <-done:
					require.Fail(t, "it restarted under a running command")
				case <-time.After(100 * time.Millisecond):
				}
				a.stops.Store(false)
			}
			assert.Equal(t, "0.2.0", within(t, done, "the update"))
		})
	}
}

// Validates: FR-1061
// A command that starts while the release downloads isn't stopped by the restart either.
func TestACommandStartedDuringTheDownloadIsWaitedFor(t *testing.T) {
	u, g, priv, program := setup(t, "0.1.0")
	publish(g, priv)
	a := newAuto(u)
	var asked atomic.Int32
	a.Busy = func() bool {
		if asked.Add(1) == 1 {
			a.busy.Store(true) // idle when asked before the download, busy from then on
			return false
		}
		return a.busy.Load()
	}
	done := a.start(t)
	require.Eventually(t, func() bool { return read(t, program) == "new program" }, 10*time.Second, time.Millisecond)
	select {
	case <-done:
		require.Fail(t, "it restarted under a running command")
	case <-time.After(100 * time.Millisecond):
	}
	a.busy.Store(false)
	assert.Equal(t, "0.2.0", within(t, done, "the update"))
}

// Validates: FR-1061
func TestAServerThatIsNeverIdleUpdatesInTheEnd(t *testing.T) {
	assert.Equal(t, 24*time.Hour, update.MaxWait)
	u, g, priv, _ := setup(t, "0.1.0")
	publish(g, priv)
	a := newAuto(u)
	a.MaxWait = 30 * time.Millisecond
	a.busy.Store(true)
	assert.Equal(t, "0.2.0", within(t, a.start(t), "the update"))
}

// Validates: FR-1061
func TestUpdatesTurnedOffDuringTheWaitAreNotInstalled(t *testing.T) {
	u, g, priv, program := setup(t, "0.1.0")
	publish(g, priv)
	a := newAuto(u)
	a.busy.Store(true)
	done := a.start(t)
	within(t, a.waiting, "that it waits")
	a.off.Store(true)
	a.busy.Store(false)
	select {
	case v := <-done:
		require.Fail(t, "it updated though updates are off", v)
	case <-time.After(100 * time.Millisecond):
	}
	assert.Equal(t, "old program", read(t, program))
}

// Validates: FR-1026
// At a check every 5 minutes, a server without internet would log 288 failures a day.
func TestARunOfFailedChecksIsToldOnce(t *testing.T) {
	u, g, _, _ := setup(t, "0.1.0")
	g.srv.Close()
	a := newAuto(u)
	a.start(t)
	require.Error(t, within(t, a.failed, "the failure"))
	time.Sleep(100 * time.Millisecond)
	assert.Empty(t, a.failed)
}
