package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/signal"
	"syscall"

	"github.com/tonimelisma/latchkey/linux/internal/browser"
	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/logins"
)

// setBrowser is latchkey browser on|off (FR-1709). On needs the owner's approval on the relay's page,
// unless this pairing has it: the server then gets their passwords.
func setBrowser(p config.Paths, args []string) error {
	if len(args) != 1 || (args[0] != config.On && args[0] != config.Off) {
		return errors.New("say latchkey browser on, or latchkey browser off")
	}
	if args[0] == config.Off {
		if err := change(p, func(s *config.Settings) { s.Browser = config.Off }); err != nil {
			return err
		}
		// The service does this too, for a list that arrives just now; this is for when it doesn't run.
		if err := logins.New(p.Logins).Remove(); err != nil {
			return fmt.Errorf("the browser is off, but your passwords couldn't be deleted from %s: %w", p.Logins, err)
		}
		fmt.Println("Done; your passwords are deleted here, and the service stops the browser within a few seconds. The sites it was signed in to stay for when you turn it on again.")
		return nil
	}
	s, err := config.Load(p)
	if errors.Is(err, os.ErrNotExist) || err == nil && s.DeviceID == "" {
		return errNotSetUp
	}
	if err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if err := checkBrowser(ctx); err != nil {
		return err
	}
	if _, err := pair(ctx, p, browserOn); err != nil {
		return err
	}
	fmt.Println("The browser is on; the service follows within a second.")
	return nil
}

func browserOn(s *config.Settings) error {
	s.Browser = config.On
	return nil
}

// checkBrowser starts the server's browsers in the service's order until one works, and says which that is. It
// installs nothing and changes nothing: which software a server has is its owner's to decide.
func checkBrowser(ctx context.Context) error {
	installed, err := browser.Installed()
	if err != nil {
		return err
	}
	var failed error
	for _, program := range installed {
		version, err := browser.Check(ctx, program)
		if err != nil {
			failed = errors.Join(failed, err)
			continue
		}
		if failed != nil {
			fmt.Printf("Not used, because it doesn't work here: %v\n", failed)
		}
		fmt.Printf("Your AI's browser here is %s, version %s; it starts, with its sandbox on.\n", program, version)
		return nil
	}
	return failed
}
