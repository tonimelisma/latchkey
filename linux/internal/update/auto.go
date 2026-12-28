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
	// MaxWait is how long a new release waits for commands to finish (FR-1061).
	MaxWait = 24 * time.Hour
	// PollEvery is how often a waiting update asks whether commands still run.
	PollEvery = time.Second
)

// Auto installs new releases while the service runs. Its restart stops every command, so it waits for
// a moment without any, MaxWait at most.
type Auto struct {
	Every, MaxWait, Poll time.Duration
	Updater              func() *Updater      // by the settings as they are now; nil while updates are off
	Busy                 func() bool          // whether a restart would stop a command
	Waiting              func(version string) // told once for each release that has to wait
	Failed               func(error)          // told of the first of a run of failures
}

// Run returns the version it installed, for the caller to exit so systemd starts it; "" when ctx ended.
func (a Auto) Run(ctx context.Context) string {
	failing := false
	for sleep(ctx, a.Every) {
		version, err := a.once(ctx)
		switch {
		case ctx.Err() != nil:
		case version != "":
			return version
		case err == nil || errors.Is(err, ErrUpToDate):
			failing = false
		case !failing:
			failing = true
			a.Failed(err)
		}
	}
	return ""
}

func (a Auto) once(ctx context.Context) (string, error) {
	u := a.Updater()
	if u == nil {
		return "", nil
	}
	rel, err := u.newer(ctx)
	if err != nil {
		return "", err
	}
	deadline := time.Now().Add(a.MaxWait)
	if a.Busy() {
		a.Waiting(rel.Version)
		if !a.idle(ctx, deadline) {
			return "", ctx.Err()
		}
		if u = a.Updater(); u == nil { // turned off meanwhile
			return "", nil
		}
	}
	version, err := u.Update(ctx) // the newest by now
	if err != nil {
		return "", err
	}
	a.idle(ctx, deadline) // a command may have started during the download
	return version, nil
}

// idle waits until nothing runs or the deadline passed; false when ctx ended first.
func (a Auto) idle(ctx context.Context, deadline time.Time) bool {
	for a.Busy() && time.Now().Before(deadline) {
		if !sleep(ctx, a.Poll) {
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
