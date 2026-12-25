package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"syscall"

	"github.com/tonimelisma/latchkey/linux/internal/browser"
	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/logins"
)

// runBrowser is what the browser container runs (linux/browser/Dockerfile): it pairs at its first
// start, printing the code, then stays connected as a machine that offers the browser and nothing
// else. A new version is a new image, so it never updates itself.
func runBrowser(p config.Paths, args []string) error {
	fs := flag.NewFlagSet("browser", flag.ContinueOnError)
	relay := fs.String("relay", os.Getenv("LATCHKEY_RELAY"), "your relay's address, https://…")
	name := fs.String("name", os.Getenv("LATCHKEY_NAME"), "the name Claude sees")
	if err := fs.Parse(args); err != nil {
		return err
	}
	chromium, err := exec.LookPath("chromium")
	if err != nil {
		return errors.New("there is no Chromium here: latchkey browser is what Latchkey's browser container runs")
	}
	s, err := config.Load(p)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if err := useRelay(&s, *relay); err != nil {
		return err
	}
	if s.Relay == "" {
		return errors.New("give your relay's address in LATCHKEY_RELAY, like https://your-relay")
	}
	browserOnly(&s, *name)
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	err = pair(ctx, p, &s)
	stop()
	if err != nil {
		return fmt.Errorf("not paired: %w", err)
	}
	saved := logins.New(p.Logins)
	return run(p, browser.New(browser.Options{Exec: chromium, Profile: p.Browser, Logger: newLogger(), Logins: saved}), saved)
}

// browserOnly turns on the browser and turns off everything else.
func browserOnly(s *config.Settings, name string) {
	never := false
	s.Shell, s.Files, s.Browser, s.AutoUpdate = config.Off, config.FilesOff, config.On, &never
	if name != "" {
		s.Name = name
	}
	if s.Name == "" {
		s.Name = "Browser" // a container's hostname is a random number
	}
}
