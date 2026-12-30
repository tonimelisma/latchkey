// Command latchkey is Latchkey's server program for Linux (spec 010; contracts/server-program.md).
//
//	latchkey install --relay https://relay.example [--name homeserver]
//	latchkey status | shell on|off | files off|read|write | browser on|off | pause | resume | rename NAME
//	latchkey activity [--check] | activity export [--from DAY] [--to DAY] | update | uninstall | version
//	latchkey run        (what the systemd service runs)
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/tonimelisma/latchkey/linux/internal/activity"
	"github.com/tonimelisma/latchkey/linux/internal/agent"
	"github.com/tonimelisma/latchkey/linux/internal/browser"
	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/devicekey"
	"github.com/tonimelisma/latchkey/linux/internal/files"
	"github.com/tonimelisma/latchkey/linux/internal/handover"
	"github.com/tonimelisma/latchkey/linux/internal/logins"
	"github.com/tonimelisma/latchkey/linux/internal/pdfpage"
	"github.com/tonimelisma/latchkey/linux/internal/setup"
	"github.com/tonimelisma/latchkey/linux/internal/shell"
	"github.com/tonimelisma/latchkey/linux/internal/tasks"
	"github.com/tonimelisma/latchkey/linux/internal/update"
)

// version is set when a release is built (-ldflags "-X main.version=…").
var version = "dev"

const usage = `Latchkey for Linux servers: your AI's access to this server, through your Latchkey relay.

  latchkey install --relay URL [--name NAME] [--browser]
                                               pair this server with your account and start the service
  latchkey status                              what is on, the relay, the name, the version
  latchkey shell on|off                        Shell: your AI runs commands as you (sudo where you allowed it without a password)
  latchkey files off|read|write                Files: your AI finds and reads, or also changes, your files
  latchkey browser on|off                      Browser: your AI uses websites in this server's Chromium or Chrome, signed in
                                               with the passwords Latchkey on your Mac sends here (asks for a code)
  latchkey pause | resume                      answer every call "paused", or stop doing so
  latchkey rename NAME                         the name your AI sees for this server
  latchkey activity [--check]                  the last 50 things your AI did here, or the last audit check
  latchkey activity export [--from DAY] [--to DAY]
                                               everything your AI did here, in full, one JSON line each
                                               (DAY is YYYY-MM-DD in UTC, both days included)
  latchkey update                              install the newest release now
  latchkey uninstall                           remove this server from your account and delete Latchkey
  latchkey version
`

func main() {
	if len(os.Args) < 2 {
		fmt.Print(usage)
		os.Exit(2)
	}
	if pdfpage.Mine(os.Args) { // started by Files, never typed
		os.Exit(pdfpage.Main(os.Args))
	}
	paths, err := config.DefaultPaths()
	if err != nil {
		fail(err)
	}
	cmd, args := os.Args[1], os.Args[2:]
	switch cmd {
	case "install":
		err = install(paths, args)
	case "run":
		err = run(paths)
	case handover.FormatCommand: // asked by the version that installed this one, never typed
		fmt.Println(handover.Format)
	case "browser":
		err = setBrowser(paths, args)
	case "status":
		err = status(paths)
	case "shell":
		err = setLevel(paths, args, func(s *config.Settings, v string) error {
			if v != config.On && v != config.Off {
				return errors.New("say latchkey shell on, or latchkey shell off")
			}
			s.Shell = v
			return nil
		})
	case "files":
		err = setLevel(paths, args, func(s *config.Settings, v string) error {
			if v != config.FilesOff && v != config.FilesRead && v != config.FilesWrite {
				return errors.New("say latchkey files off, read, or write")
			}
			s.Files = v
			return nil
		})
	case "pause", "resume":
		err = change(paths, func(s *config.Settings) { s.Paused = cmd == "pause" })
		if err == nil && cmd == "pause" {
			fmt.Println("Paused: your AI's calls are answered \"paused\" and running commands were stopped. latchkey resume turns access back on.")
		} else if err == nil {
			fmt.Println("Resumed: your AI can use this server again.")
		}
	case "rename":
		name := strings.TrimSpace(strings.Join(args, " "))
		if name == "" {
			err = errors.New("say the new name: latchkey rename homeserver")
			break
		}
		err = change(paths, func(s *config.Settings) { s.Name = name })
		if err == nil {
			fmt.Printf("Renamed to %q. The relay keeps names unique: latchkey status shows the name in a moment.\n", name)
		}
	case "activity":
		err = showActivity(paths, args)
	case "update":
		err = updateNow(paths)
	case "uninstall":
		err = uninstall(paths)
	case "version", "--version", "-v":
		fmt.Println("latchkey " + version)
	case "help", "--help", "-h":
		fmt.Print(usage)
	default:
		fmt.Print(usage)
		os.Exit(2)
	}
	if err != nil {
		fail(err)
	}
}

func fail(err error) {
	fmt.Fprintln(os.Stderr, "latchkey: "+err.Error())
	os.Exit(1)
}

var errNotSetUp = errors.New("this server isn't set up yet: run latchkey install --relay https://your-relay")

func change(p config.Paths, f func(*config.Settings)) error {
	s, err := config.Load(p)
	if errors.Is(err, os.ErrNotExist) {
		return errNotSetUp
	}
	if err != nil {
		return err
	}
	f(&s)
	return config.Save(p, s)
}

func setLevel(p config.Paths, args []string, f func(*config.Settings, string) error) error {
	if len(args) != 1 {
		return errors.New("give one value, for example latchkey shell off")
	}
	var inner error
	err := change(p, func(s *config.Settings) { inner = f(s, strings.ToLower(args[0])) })
	if inner != nil {
		return inner
	}
	if err == nil {
		fmt.Println("Done; the service follows within a second.")
	}
	return err
}

func install(p config.Paths, args []string) error {
	fs := flag.NewFlagSet("install", flag.ContinueOnError)
	relay := fs.String("relay", "", "your relay's address, https://…")
	name := fs.String("name", "", "the name your AI sees (default: the hostname)")
	withBrowser := fs.Bool("browser", false, "turn the browser on too (latchkey browser on)")
	noService := fs.Bool("no-service", false, "pair only; don't install the systemd service (for tests and development)")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if !*noService {
		if err := setup.Check(); err != nil {
			return err
		}
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if *withBrowser {
		if err := checkBrowser(ctx); err != nil {
			return err
		}
	}
	edit := func(s *config.Settings) error {
		if err := useRelay(s, *relay); err != nil {
			return err
		}
		if s.Relay == "" {
			return errors.New("give your relay's address: latchkey install --relay https://your-relay")
		}
		if *name != "" {
			s.Name = *name
		}
		if *withBrowser {
			s.Browser = config.On
		}
		return nil
	}
	if _, err := edited(p, edit); err != nil {
		return err
	}
	program, err := setup.InstallProgram(p)
	if err != nil {
		return fmt.Errorf("couldn't put the program in %s: %w", p.Program, err)
	}
	s, err := pair(ctx, p, edit)
	if err != nil {
		return err
	}
	if *noService {
		fmt.Println("Paired. Start it with: latchkey run")
		return nil
	}
	fmt.Println("\nStarting the service (sudo may ask for your password once)…")
	if err := setup.InstallService(p, setup.Terminal); err != nil {
		return err
	}
	fmt.Printf("\nDone. Your AI can reach this server through your Latchkey connector.\nShell is %s, Files is %s and Browser is %s; change them with latchkey shell, latchkey files and latchkey browser.\n"+
		"Program: %s (the latchkey command is in %s; log in again if your shell doesn't find it yet)\n",
		s.Shell, filesWord(s.Files), browserWord(s), program, p.Command)
	return nil
}

// useRelay takes the relay's address given on the command line; empty keeps the saved one.
func useRelay(s *config.Settings, relay string) error {
	if relay == "" {
		return nil
	}
	r := strings.TrimRight(strings.TrimSpace(relay), "/")
	// Plain http only for a relay on this machine, or a test relay when asked for explicitly.
	if !strings.HasPrefix(r, "https://") && !strings.HasPrefix(r, "http://localhost") &&
		(!strings.HasPrefix(r, "http://") || os.Getenv("LATCHKEY_TEST_INSECURE_RELAY") != "1") {
		return errors.New("the relay's address starts with https://")
	}
	if r != s.Relay {
		s.DeviceID = "" // another relay: pair again
	}
	s.Relay = r
	return nil
}

// edited is the settings, or a new server's, with edit's change.
func edited(p config.Paths, edit func(*config.Settings) error) (config.Settings, error) {
	s, err := config.Load(p)
	if errors.Is(err, os.ErrNotExist) {
		s, err = config.Defaults(), nil
	}
	if err != nil {
		return s, err
	}
	return s, edit(&s)
}

// pair saves edit's change to the settings, first connecting this machine to the Owner's account with a
// code unless it already is. A pairing the Owner approved without the browser doesn't cover it (FR-1722),
// so turning it on makes a new one, which takes the old one's place once it is approved. Until then
// nothing changes; the service then removes what the old one left (agent.prepareBrowser).
func pair(ctx context.Context, p config.Paths, edit func(*config.Settings) error) (config.Settings, error) {
	s, err := edited(p, edit)
	if err != nil {
		return s, err
	}
	old := s
	oldKey, keyErr := devicekey.Load(p.Key)
	paired := s.DeviceID != "" && keyErr == nil
	withBrowser := s.Browser == config.On
	if paired && (!withBrowser || s.TakesLogins) {
		return s, config.Save(p, s)
	}
	key, err := devicekey.New()
	if err != nil {
		return s, err
	}
	pairing, err := setup.Start(ctx, s.Relay, s.MachineName(), key.PublicKey(), withBrowser)
	if err != nil {
		return s, err
	}
	fmt.Printf("\nTo connect this server to your Latchkey account, open\n\n    %s\n\non any device where you're signed in to the relay, and enter the code\n\n    %s\n\n(The code works for %d minutes. Waiting…)\n",
		pairing.VerificationURI, pairing.UserCode, pairing.ExpiresIn/60)
	done, err := setup.Wait(ctx, s.Relay, pairing)
	if err != nil {
		return s, err
	}
	// The wait can take minutes: what the Owner changed meanwhile, such as a pause, stays.
	if s, err = edited(p, edit); err != nil {
		return s, err
	}
	s.DeviceID, s.TakesLogins = done.DeviceID, withBrowser
	if !withBrowser {
		s.Browser = config.Off // turned on meanwhile, it was approved for the old pairing
	}
	if paired {
		s.ConnectAfter = time.Now().Add(agent.UnpairTime)
	}
	if err := key.Save(p.Key); err != nil {
		return s, err
	}
	if err := config.Save(p, s); err != nil {
		if keyErr == nil {
			err = errors.Join(err, oldKey.Save(p.Key))
		}
		return s, err
	}
	if !paired {
		fmt.Printf("Paired as %q.\n", done.Name)
		return s, nil
	}
	if err := agent.Unpair(ctx, old, oldKey, version); err != nil {
		fmt.Printf("Approved, but this server's earlier pairing couldn't be removed (%v): remove it on the relay's account page.\n", err)
	}
	// The service may connect now. What the Owner changed meanwhile stays; unsaved, the time ends by itself.
	return edited(p, func(now *config.Settings) error {
		now.ConnectAfter = time.Time{}
		return config.Save(p, *now)
	})
}

func filesWord(level string) string {
	switch level {
	case config.FilesRead:
		return "read only"
	case config.FilesWrite:
		return "read & write"
	}
	return "off"
}

func browserWord(s config.Settings) string {
	if s.Browser == config.On {
		return config.On
	}
	return config.Off
}

func status(p config.Paths) error {
	s, err := config.Load(p)
	if errors.Is(err, os.ErrNotExist) {
		fmt.Println("Latchkey isn't set up here. Run latchkey install --relay https://your-relay")
		return nil
	}
	if err != nil {
		return err
	}
	paired := "not paired (run latchkey install)"
	if s.DeviceID != "" {
		paired = "paired"
	}
	fmt.Printf("Latchkey %s\nRelay: %s (%s)\nName: %s\nShell: %s\nFiles: %s\nBrowser: %s\n", version, s.Relay, paired, s.MachineName(), s.Shell, filesWord(s.Files), browserWord(s))
	if s.Paused {
		fmt.Println("Paused: every call is answered \"paused\" (latchkey resume)")
	}
	if out, err := exec.CommandContext(context.Background(), "systemctl", "is-active", "latchkey").Output(); err == nil || len(out) > 0 {
		fmt.Println("Service: " + strings.TrimSpace(string(out)))
	}
	connected := func(e *activity.Entry) bool { return e.Kind == "event" && strings.HasPrefix(e.Text, "Connected to ") }
	if last, _, err := logFiles(p).Newest(1, connected); err == nil && len(last) == 1 {
		fmt.Printf("Last connected: %s, %s\n", last[0].At.Local().Format("2006-01-02 15:04"), strings.TrimPrefix(last[0].Text, "Connected to "))
	}
	return nil
}

// logFiles is where the activity log is: the daily files and the single file of earlier versions.
func logFiles(p config.Paths) activity.Files {
	return activity.Files{Dir: p.Activity, Old: p.ActivityV0}
}

func showActivity(p config.Paths, args []string) error {
	files := logFiles(p)
	if len(args) > 0 && args[0] == "export" {
		return exportActivity(p, files, args[1:])
	}
	check := len(args) > 0 && args[0] == "--check"
	keep := func(e *activity.Entry) bool {
		e.Result = nil // not printed
		return true
	}
	n := 50
	if check {
		keep = func(e *activity.Entry) bool { return strings.HasPrefix(e.Text, "Audit check") }
		n = 1
	}
	entries, skipped, err := files.Newest(n, keep)
	if errors.Is(err, os.ErrNotExist) {
		fmt.Println("Nothing yet.")
		return nil
	}
	if err != nil {
		return err
	}
	switch {
	case check && len(entries) == 1:
		fmt.Printf("%s  %s\n(The service compares its log with the relay's audit every time it connects.)\n",
			entries[0].At.Local().Format("2006-01-02 15:04:05"), entries[0].Text)
	case check:
		fmt.Println("No audit check yet; the service runs one each time it connects.")
	default:
		activity.Print(os.Stdout, entries, n)
	}
	if skipped > 0 {
		fmt.Printf("(%s of the log couldn't be read and left out.)\n", lines(skipped))
	}
	return nil
}

// lines is "1 line" or "3 lines".
func lines(n int) string {
	if n == 1 {
		return "1 line"
	}
	return fmt.Sprintf("%d lines", n)
}

// exportActivity writes the whole log, or the days asked for, in the export line every side
// writes (FR-1059; spec 001 contracts/trace-files.md "The export line").
func exportActivity(p config.Paths, files activity.Files, args []string) error {
	fs := flag.NewFlagSet("activity export", flag.ContinueOnError)
	from := fs.String("from", "", "the first day, YYYY-MM-DD in UTC (default: the first there is)")
	to := fs.String("to", "", "the last day, YYYY-MM-DD in UTC (default: today)")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if fs.NArg() > 0 {
		return errors.New("say latchkey activity export [--from YYYY-MM-DD] [--to YYYY-MM-DD]")
	}
	_, skipped, err := files.Export(os.Stdout, machineName(p, files), *from, *to)
	if errors.Is(err, os.ErrNotExist) {
		fmt.Fprintln(os.Stderr, "Nothing yet.")
		return nil
	}
	if skipped > 0 {
		fmt.Fprintf(os.Stderr, "latchkey: %s of the log couldn't be read and left out.\n", lines(skipped))
	}
	return err
}

// machineName is this server's name as the relay last gave it (the name Claude sees and the
// relay's trace uses), else the name in its settings.
func machineName(p config.Paths, files activity.Files) string {
	const prefix = "Connected as "
	connected := func(e *activity.Entry) bool { return e.Kind == "event" && strings.HasPrefix(e.Public, prefix) }
	if last, _, err := files.Newest(1, connected); err == nil && len(last) == 1 {
		if name, err := strconv.Unquote(strings.TrimPrefix(last[0].Public, prefix)); err == nil && name != "" {
			return name
		}
	}
	s, err := config.Load(p)
	if err != nil {
		s = config.Defaults()
	}
	return s.MachineName()
}

func updateNow(p config.Paths) error {
	s, err := config.Load(p)
	if err != nil {
		return err
	}
	v, err := update.New(p, s, version).Update(context.Background())
	if errors.Is(err, update.ErrUpToDate) {
		fmt.Println("Latchkey " + version + " is the newest.")
		return nil
	}
	if err != nil {
		return err
	}
	if pid := servicePID(); pid > 0 && handover.Takes(context.Background(), program(p)) && syscall.Kill(pid, syscall.SIGUSR1) == nil {
		fmt.Println("Installed " + v + "; the service goes over to it now. Running commands and open pages go on.")
		return nil
	}
	fmt.Println("Installed " + v + "; restarting the service (sudo may ask for your password)…")
	return setup.Terminal("sudo", "systemctl", "restart", "latchkey")
}

// servicePID is the running service's process, 0 when there is none.
func servicePID() int {
	out, err := exec.CommandContext(context.Background(), "systemctl", "show", "--property", "MainPID", "--value", "latchkey").Output()
	if err != nil {
		return 0
	}
	pid, _ := strconv.Atoi(strings.TrimSpace(string(out)))
	return pid
}

func uninstall(p config.Paths) error {
	s, err := config.Load(p)
	if err == nil && s.DeviceID != "" {
		if key, err := devicekey.Load(p.Key); err == nil {
			if err := agent.Unpair(context.Background(), s, key, version); err != nil {
				fmt.Printf("Couldn't tell the relay (%v); remove this server on the relay's account page too.\n", err)
			} else {
				fmt.Println("Removed from your account.")
			}
		}
	}
	fmt.Println("Stopping and removing the service (sudo may ask for your password)…")
	serviceErr := setup.RemoveService(p, setup.Terminal)
	if err := setup.RemoveFiles(p); err != nil {
		return err
	}
	if serviceErr != nil {
		return fmt.Errorf("the files are gone, but removing the service failed: %w", serviceErr)
	}
	fmt.Println("Latchkey is uninstalled; nothing of it is left on this server.")
	return nil
}

func newLogger() *slog.Logger {
	return slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{Level: slog.LevelInfo}))
}

// run is the service: connected until systemd stops it, updating itself.
func run(p config.Paths) error {
	logger := newLogger()
	handed, handedErr := handover.Taken() // before anything starts a program
	saved := logins.New(p.Logins)
	log, err := activity.Open(logFiles(p))
	if err != nil {
		return err
	}
	s, _ := config.Load(p)
	up := update.New(p, s, version)
	rollBack, awaiting := up.Started()
	if rollBack {
		log.Problem("update", "Version %s went back to the previous version: it never connected", version)
		os.Exit(1) // systemd starts the previous version
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	ctx, end := context.WithCancelCause(ctx)
	defer end(nil)
	if awaiting {
		go func() {
			time.Sleep(3 * time.Minute)
			if !up.Confirmed() {
				if up.RollBack("not welcomed within 3 minutes") == nil {
					log.Problem("update", "Version %s went back to the previous version: the relay didn't welcome it within 3 minutes", version)
					end(ending(handover.Takes(ctx, program(p))))
				}
			}
		}()
	}
	var commands json.RawMessage
	if handed != nil {
		commands = handed.Shell
	}
	sh, lost := shell.Resume(p, commands)
	if err := errors.Join(handedErr, lost); err != nil {
		log.Problem("update", "Not all of what ran before the update goes on: %v", err)
	}
	whole := files.New(p)
	pages := browser.New(browser.Options{
		Profile: p.Browser, Logger: logger, Logins: saved, Files: whole, Downloads: filepath.Join(p.Home, "Downloads"), Saving: p.Saving,
	})
	if handed != nil && len(handed.Browser) > 0 {
		if err := pages.Resume(handed.Browser); err != nil {
			log.Problem("update", "Not all pages open before the update stay open: %v", err)
		}
	}
	kept := tasks.Open(p.Tasks, logger, sh.Ongoing)
	kept.Ended = func(id, tool, status string, took time.Duration) {
		log.Event("task", "Task %s (%s) ended after %s: %s", id, tool, took.Round(time.Second), status)
	}
	a := &agent.Agent{
		Paths: p, Version: version, Logger: logger, Log: log,
		Shell: sh, Files: whole, Logins: saved, Tasks: kept,
		Browser:   pages,
		OnWelcome: up.Confirm,
		Updating:  up.Replaced,
		Stopping: func() bool {
			out, _ := exec.CommandContext(context.Background(), "systemctl", "is-system-running").Output()
			return strings.TrimSpace(string(out)) == "stopping"
		},
	}
	if handed == nil {
		log.Event("app", "Latchkey %s started", version)
	} else {
		log.Event("app", "Latchkey %s took over from %s with %s and %s", version, handed.From,
			counted(sh.Running(), "running command"), counted(pages.Open(), "open page"))
	}
	go autoUpdate(ctx, p, sh, a.Browser, log, logger, func(takesOver bool) { end(ending(takesOver)) })
	go updateAsked(ctx, p, up, end)
	err = a.Run(ctx)
	if errors.Is(context.Cause(ctx), agent.ErrHandingOver) {
		err = handOver(p, a, log) // comes back only when that failed
		log.Problem("update", "The commands couldn't be handed over, so they are stopped: %v", err)
		a.Close()
	}
	log.Event("app", "Latchkey %s stopped", version)
	return err
}

// program is the installed program, which is another version than this one after an update.
func program(p config.Paths) string { return filepath.Join(p.Program, "latchkey") }

// ending is why the service ends for the version just installed.
func ending(takesOver bool) error {
	if takesOver {
		return agent.ErrHandingOver
	}
	return agent.ErrUpdating
}

func counted(n int, what string) string {
	if n == 1 {
		return "1 " + what
	}
	return fmt.Sprintf("%d %ss", n, what)
}

// handOver replaces this program with the installed one, which goes on with the commands, the pages and the tasks (ADR
// 0289).
func handOver(p config.Paths, a *agent.Agent, log *activity.Log) error {
	pages, pipes, err := a.Browser.HandOver()
	if err != nil {
		log.Problem("update", "The open pages couldn't be handed over, so they are closed: %v", err)
		a.Browser.Close()
	}
	commands, keep, shellBack, err := a.Shell.HandOver()
	if err != nil {
		return err
	}
	tasksBack := a.Tasks.HandOver()
	log.Event("app", "Latchkey %s hands over to the version just installed", version)
	err = handover.To(program(p), handover.State{From: version, Shell: commands, Browser: pages}, append(keep, pipes...))
	tasksBack()
	shellBack()
	return err
}

// updateAsked ends the service for the version that latchkey update installed.
func updateAsked(ctx context.Context, p config.Paths, up *update.Updater, end context.CancelCauseFunc) {
	asked := make(chan os.Signal, 1)
	signal.Notify(asked, syscall.SIGUSR1)
	defer signal.Stop(asked)
	select {
	case <-ctx.Done():
	case <-asked:
		if up.Replaced() {
			end(ending(handover.Takes(ctx, program(p))))
		}
	}
}

// autoUpdate installs a new release and has end end the service for it: at once when that version takes over the
// commands and no script runs in a page, or else once nothing runs.
func autoUpdate(ctx context.Context, p config.Paths, sh *shell.Shell, b *browser.Browser, log *activity.Log, logger *slog.Logger,
	end func(takesOver bool),
) {
	v, takesOver := update.Auto{
		Every: update.CheckEvery, MaxWait: update.MaxWait, Poll: update.PollEvery,
		Updater: func() *update.Updater {
			s, err := config.Load(p)
			if err != nil || !s.AutoUpdates() {
				return nil
			}
			return update.New(p, s, version)
		},
		Busy:      b.Unsettled,
		Stops:     func() bool { return sh.Busy() || b.Busy() },
		TakesOver: func() bool { return handover.Takes(ctx, program(p)) },
		Waiting: func(v string) {
			log.Event("update", "Version %s is out; installing it when no page is in the middle of something, within %d hours", v, int(update.MaxWait.Hours()))
		},
		Failed: func(err error) {
			logger.Warn("update check failed", "err", err)
			log.Private("update", true, "The update check failed: "+err.Error(), "The update check failed: "+agent.DescribeUpdate(err))
		},
	}.Run(ctx)
	if v != "" {
		log.Event("update", "Updated from %s to %s; restarting", version, v)
		end(takesOver)
	}
}
