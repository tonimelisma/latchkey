package update

import (
	"context"
	"errors"
	"time"
)

const (
	// CheckEvery is how often a server looks for a new release (FR-1026): 12 of the 60 requests an
	// hour GitHub answers one address without a sign-in.
	CheckEvery = 5 * time.Minute
	// MaxWait is how long a new release waits for work it would stop (FR-1061).
	MaxWait = 24 * time.Hour
	// PollEvery is how often a waiting update asks whether that work still runs.
	PollEvery = time.Second
)

// Auto installs new releases while the service runs. The new version takes over the running commands (ADR 0289), so it
// waits only for what can't be handed over, and for every command when that version doesn't take them; MaxWait at most.
type Auto struct {
	Every, MaxWait, Poll time.Duration
	Updater              func() *Updater      // by the settings as they are now; nil while updates are off
	Busy                 func() bool          // whether something runs that can't be handed over
	Stops                func() bool          // whether a plain restart would stop something
	TakesOver            func() bool          // whether the program just installed takes over running work
	Waiting              func(version string) // told once for each release that has to wait
	Failed               func(error)          // told of the first of a run of failures
}

// Run returns the version it installed, for the caller to hand over to, or else to exit so that systemd starts it; ""
// when ctx ended.
func (a Auto) Run(ctx context.Context) (version string, takesOver bool) {
	failing := false
	for sleep(ctx, a.Every) {
		version, takesOver, err := a.once(ctx)
		switch {
		case ctx.Err() != nil:
		case version != "":
			return version, takesOver
		case err == nil || errors.Is(err, ErrUpToDate):
			failing = false
		case !failing:
			failing = true
			a.Failed(err)
		}
	}
	return "", false
}

func (a Auto) once(ctx context.Context) (string, bool, error) {
	u := a.Updater()
	if u == nil {
		return "", false, nil
	}
	rel, err := u.newer(ctx)
	if err != nil {
		return "", false, err
	}
	deadline := time.Now().Add(a.MaxWait)
	if a.Busy() {
		a.Waiting(rel.Version)
		if !idle(ctx, a.Busy, a.Poll, deadline) {
			return "", false, ctx.Err()
		}
		if u = a.Updater(); u == nil { // turned off meanwhile
			return "", false, nil
		}
	}
	version, err := u.Update(ctx) // the newest by now
	if err != nil {
		return "", false, err
	}
	takesOver, busy := a.TakesOver(), a.Busy
	if !takesOver {
		busy = a.Stops
	}
	idle(ctx, busy, a.Poll, deadline) // also what started during the download
	return version, takesOver, nil
}

// idle waits until nothing runs or the deadline passed; false when ctx ended first.
func idle(ctx context.Context, busy func() bool, poll time.Duration, deadline time.Time) bool {
	for busy() && time.Now().Before(deadline) {
		if !sleep(ctx, poll) {
			return false
		}
	}
	return true
}

// sleep is false when ctx ended first.
func sleep(ctx context.Context, d time.Duration) bool {
	select {
	case <-ctx.Done():
		return false
	case <-time.After(d):
		return true
	}
}
