// Package shell is Shell on a Linux server (spec 010 FR-1030 to FR-1033): the same two
// tools as the Mac's, commands in a bash login shell in a terminal, jobs that keep running, sudo
// that never waits for a password, and what a command leaves running stopped when it finishes
// unless Claude asked to keep it. There is no write fence (decided 2026-10-31: it blocks sudo).
package shell

import (
	"context"
	"crypto/rand"
	"encoding/base32"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/creack/pty"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// Limits (as the Mac's, spec 004).
const (
	maxRunning = 32
	maxWait    = 180 // seconds: a long job needs a check every 3 minutes (problem report, 2026-12-02)
	// deadlineMS is shell_run's and shell_check's: the longest wait and 15 s for the answer, within
	// the relay's 200 s cap (ADR 0233).
	deadlineMS   = 195_000
	maxKeep      = 24 * time.Hour
	finishedKept = 10 * time.Minute // finished jobs are listed this long
)

// Shell runs commands.
type Shell struct {
	// Long is how long a command must run for its end to be told; set before any command runs.
	Long time.Duration

	paths  config.Paths
	groups *Groups // nil: leftovers can't be stopped reliably
	warn   string  // said in every Shell answer when groups is nil (FR-330's rule)
	bash   string
	sudo   string // the real sudo, "" if none
	now    func() time.Time

	mu       sync.Mutex
	jobs     map[string]*job
	quit     chan struct{}
	disabled string                            // why commands are refused (Shell off or paused); "" while they may start
	onLong   func(*agentproto.CommandFinished) // told of long commands that ended by themselves
	starting int                               // commands past the limit check and not yet in jobs: they count toward it
	changing int                               // jobs being finished or cleaned up
	held     chan struct{}                     // while the jobs are handed over: closed if they go on here after all; nil otherwise
}

// SetEnabled lets commands start, or refuses them from now on with the reason, under the same
// lock start takes: a call that read the settings just before Shell was turned off can't start a
// command after it (security review, 2026-10-31). Turning Shell off then stops what runs.
func (s *Shell) SetEnabled(on bool, why string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if on {
		s.disabled = ""
	} else {
		s.disabled = why
	}
}

// OnLong has tell called when a command that ran long ends by itself (FR-1037), instead of the function
// given before; nil: nobody is told.
func (s *Shell) OnLong(tell func(*agentproto.CommandFinished)) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.onLong = tell
}

type job struct {
	id, command, folder string
	pid                 int
	pty                 *os.File
	read                chan struct{} // closed when nobody reads the terminal any more
	out                 *buffer
	done                chan struct{}
	exit                int
	started, finished   time.Time
	keep                time.Duration
	leaseUntil          time.Time
	scratch, group      string
	cleaned             bool
	stopped             string // why it was stopped, if it was
	leftover            string // what its cleanup did, for the answer
}

const stoppedAtSudo = "sudo asked for a password"

// New prepares Shell: the sudo wrapper, and the control groups (whose absence is said in every
// answer). It removes what an earlier run left (FR-324's rule).
func New(p config.Paths) *Shell {
	s, _ := Resume(p, nil)
	return s
}

// Resume is New with the commands that the version before this one handed over (HandOver), if any. The error says
// what of them was lost; Shell works all the same.
func Resume(p config.Paths, handed json.RawMessage) (*Shell, error) {
	s := &Shell{paths: p, jobs: map[string]*job{}, now: time.Now, Long: agentproto.LongCommand, quit: make(chan struct{})}
	s.bash = firstExisting("/bin/bash", "/usr/bin/bash", "/bin/sh")
	s.sudo = firstExisting("/usr/bin/sudo", "/bin/sudo", "/usr/local/bin/sudo")
	if err := s.writeSudoWrapper(); err != nil {
		s.warn = "The sudo wrapper couldn't be written (" + err.Error() + "); sudo may wait for a password."
	}
	g, err := OpenGroups()
	if err != nil {
		s.warn = strings.TrimSpace(s.warn + " What commands leave running may not be stopped: " + err.Error() + ".")
	} else {
		s.groups = g
	}
	var lost error
	if len(handed) > 0 {
		lost = s.takeOver(handed)
	}
	s.mu.Lock()
	mine := map[string]bool{}
	for id := range s.jobs {
		mine[id] = true
	}
	s.mu.Unlock()
	if s.groups != nil {
		for _, old := range g.Leftovers() {
			if !mine[filepath.Base(old)] {
				_, _ = g.Kill(old)
			}
		}
	}
	scratch, _ := os.ReadDir(p.Jobs) // the folders of an earlier run
	for _, old := range scratch {
		if !mine[old.Name()] {
			_ = os.RemoveAll(filepath.Join(p.Jobs, old.Name()))
		}
	}
	go s.reap()
	return s, lost
}

func firstExisting(paths ...string) string {
	for _, p := range paths {
		if _, err := os.Stat(p); err == nil {
			return p
		}
	}
	return ""
}

// writeSudoWrapper puts a sudo first on every command's PATH that runs the real one with -n, so
// it answers at once instead of waiting for a password (FR-1031).
func (s *Shell) writeSudoWrapper() error {
	if s.sudo == "" {
		return nil
	}
	if err := os.MkdirAll(s.paths.Bin, 0o700); err != nil {
		return err
	}
	script := "#!/bin/sh\n# Latchkey: sudo never waits for a password here (spec 010 FR-1031).\nexec " + s.sudo + " -n \"$@\"\n"
	return config.WriteAtomic(filepath.Join(s.paths.Bin, "sudo"), []byte(script), 0o755)
}

// Tools are Shell's tools while it is on.
func (s *Shell) Tools() []tools.Tool {
	return []tools.Tool{
		{
			Def: tools.Make(tools.Spec{
				Name: "shell_run", Title: "Run a Command",
				Description: "Runs a command in bash (a login shell) on the server, as the owner's account. Waits up to wait seconds (default 30, most 180); " +
					"a longer command keeps running as a job (check it with shell_check). With job and input: types input into that job (then Enter unless " +
					"enter is false). With job and stop: stops it (Ctrl-C, then forcibly). sudo works for what the owner allowed without a password, and " +
					"answers at once otherwise; it never waits for one. Each command has its own scratch folder ($LATCHKEY_SCRATCH, also $TMPDIR), deleted " +
					"when it finishes. Whatever it leaves running is stopped when it finishes, unless keep_minutes asks to keep it (checking the job keeps " +
					"it longer; 24 hours at most).",
				Input: map[string]any{
					"command":      tools.String("The command line"),
					"folder":       tools.String("Run in this folder (default: home)"),
					"wait":         tools.Integer("Seconds to wait for it to finish (1 to 180, default 30)"),
					"keep_minutes": tools.Integer("Keep what it leaves running, and its scratch folder, this many minutes after it finishes (0 to 1440)"),
					"job":          tools.String("A running job's id, to type into or stop"),
					"input":        tools.String("With job: what to type"),
					"enter":        tools.Bool("With input: press Enter after (default true)"),
					"stop":         tools.Bool("With job: stop it"),
				},
				Destructive: true, OpenWorld: true, DeadlineMS: deadlineMS,
			}),
			Run: s.run,
		},
		{
			Def: tools.Make(tools.Spec{
				Name: "shell_check", Title: "Check Commands",
				Description: "With job: shows that job's new output since the last check and whether it has finished, waiting up to wait seconds; for a " +
					"job whose leftovers are kept, checking keeps them longer. Without: lists running jobs, those whose leftovers are kept, and those " +
					"finished in the last 10 minutes. With job and offset: reads the job's whole output again from there, such as what an answer left out; " +
					"it doesn't wait.",
				Input: map[string]any{
					"job":    tools.String("The job id from shell_run"),
					"wait":   tools.Integer("Seconds to wait for more output or the end (0 to 180, default 10)"),
					"offset": tools.Integer("With job: read its output from this character on (0: its start)"),
					"length": tools.Integer("With offset: how many characters to give (default: as many as fit in one answer)"),
				},
				ReadOnly: true, DeadlineMS: deadlineMS,
			}),
			Run: s.check,
		},
	}
}

func (s *Shell) run(ctx context.Context, a tools.Args) tools.Result {
	if a.Has("job") {
		id, _ := a.String("job")
		j := s.job(id)
		if j == nil {
			return s.answer(tools.Failf("No job %q; shell_check lists the jobs.", id))
		}
		if stop, _ := a.Bool("stop", false); stop {
			s.stop(j, "stopped by the AI")
			<-j.done
			return s.answer(tools.Text(s.report(j, false)))
		}
		input, err := a.String("input")
		if err != nil || !a.Has("input") {
			return s.answer(tools.Failf("With job, give input to type or stop: true."))
		}
		enter, _ := a.Bool("enter", true)
		if enter {
			input += "\r"
		}
		if _, err := j.pty.Write([]byte(input)); err != nil {
			return s.answer(tools.Failf("Couldn't type into job %s: it has finished.", id))
		}
		return s.wait(ctx, j, 2)
	}
	command, err := a.String("command")
	if err != nil || strings.TrimSpace(command) == "" {
		return s.answer(tools.Failf("Give a command."))
	}
	wait, err := a.Int("wait", 30, 1, maxWait)
	if err != nil {
		return s.answer(tools.Failf("%v", err))
	}
	keep, err := a.Int("keep_minutes", 0, 0, 1440)
	if err != nil {
		return s.answer(tools.Failf("%v", err))
	}
	folder, _ := a.String("folder")
	j, err := s.start(command, folder, time.Duration(keep)*time.Minute)
	if err != nil {
		return s.answer(tools.Failf("%v", err))
	}
	r := s.wait(ctx, j, wait)
	select {
	case <-j.done:
	default:
		r.Goes = s.ongoing(j)
	}
	return r
}

const refStart = "shell:"

// Ongoing is the work that the version before this one gave the reference to, nil when it isn't here: it was no
// command's, or wasn't handed over.
func (s *Shell) Ongoing(ref string) *tools.Ongoing {
	id, mine := strings.CutPrefix(ref, refStart)
	if j := s.job(id); mine && j != nil {
		return s.ongoing(j)
	}
	return nil
}

// ongoing is a command that goes on after its call, as a task (ADR 0280).
func (s *Shell) ongoing(j *job) *tools.Ongoing {
	return &tools.Ongoing{
		Ref:   refStart + j.id,
		About: "The command goes on as job " + j.id + ". shell_check shows its output so far; shell_run with job types into it or stops it.",
		Done:  j.done,
		// All of its newest output, also what was shown on the way: whoever gets this may not have asked.
		Result: func() tools.Result { j.out.tellAgain(); return s.answer(tools.Text(s.report(j, false))) },
		Stop:   func() { s.stop(j, "stopped by the AI's app") },
		Untold: j.out.tellAgain,
	}
}

// start launches a command.
func (s *Shell) start(command, folder string, keep time.Duration) (*job, error) {
	s.mu.Lock()
	if s.disabled != "" {
		why := s.disabled
		s.mu.Unlock()
		return nil, errors.New(why)
	}
	// Counted and reserved under one lock: calls arriving together all saw room and started 40
	// commands (a test, 2026-11-28).
	if s.held != nil {
		s.mu.Unlock()
		return nil, errors.New("the server is going over to a new version of Latchkey; run it again in a moment")
	}
	running := s.starting
	for _, j := range s.jobs {
		if j.finished.IsZero() {
			running++
		}
	}
	if running >= maxRunning {
		s.mu.Unlock()
		return nil, fmt.Errorf("%d commands are running, the most at once; wait for one to finish or stop one", maxRunning)
	}
	s.starting++
	s.mu.Unlock()
	added := false
	defer func() {
		if !added {
			s.mu.Lock()
			s.starting--
			s.mu.Unlock()
		}
	}()
	dir := s.paths.Home
	if f := strings.TrimSpace(folder); f != "" {
		switch {
		case f == "~":
		case strings.HasPrefix(f, "~/"):
			dir = filepath.Join(s.paths.Home, f[2:])
		case filepath.IsAbs(f):
			dir = f
		default:
			dir = filepath.Join(s.paths.Home, f)
		}
	}
	if info, err := os.Stat(dir); err != nil || !info.IsDir() {
		return nil, fmt.Errorf("the folder %s doesn't exist", dir)
	}
	id := newID()
	j := &job{id: id, command: command, folder: dir, out: &buffer{}, done: make(chan struct{}), keep: keep, started: s.now()}
	j.scratch = filepath.Join(s.paths.Jobs, id)
	if err := os.MkdirAll(j.scratch, 0o700); err != nil {
		return nil, fmt.Errorf("couldn't make the command's scratch folder: %w", err)
	}
	var groupFile *os.File
	if s.groups != nil {
		path, f, err := s.groups.New(id)
		if err == nil {
			j.group, groupFile = path, f
		}
	}
	cmd := exec.CommandContext(context.Background(), s.bash, "-l", "-c", `PATH="$LATCHKEY_BIN:$PATH"; export PATH; eval "$LATCHKEY_COMMAND"`) //nolint:gosec // Shell runs the Owner's commands for Claude, by design (FR-1030); the command is passed in the environment, not spliced in
	cmd.Dir = dir
	cmd.Env = append(baseEnv(),
		"LATCHKEY_COMMAND="+command, "LATCHKEY_BIN="+s.paths.Bin, "LATCHKEY_JOB="+id,
		"LATCHKEY_SCRATCH="+j.scratch, "TMPDIR="+j.scratch, "TERM=xterm-256color",
	)
	j.out.notify = func() { s.stop(j, stoppedAtSudo) }
	f, err := pty.StartWithAttrs(cmd, &pty.Winsize{Rows: 50, Cols: 200}, procAttr(groupFile))
	if groupFile != nil {
		_ = groupFile.Close()
	}
	if err != nil {
		_ = os.RemoveAll(j.scratch)
		if j.group != "" {
			_, _ = s.groups.Kill(j.group)
		}
		return nil, fmt.Errorf("the command couldn't start: %w", err)
	}
	j.pid = cmd.Process.Pid
	_ = cmd.Process.Release() // reap waits for it
	if j.pty, err = terminal(f); err != nil {
		_ = syscall.Kill(-j.pid, syscall.SIGKILL)
		go reap(j.pid)
		if j.group != "" {
			_, _ = s.groups.Kill(j.group)
		}
		return nil, fmt.Errorf("the command's terminal can't be used: %w", err)
	}
	s.mu.Lock()
	s.jobs[id] = j
	s.starting--
	added = true
	turnedOff := s.disabled // turned off while it was starting: StopAll may have missed it
	s.follow(j)
	s.mu.Unlock()
	go s.finish(j)
	if turnedOff != "" {
		s.stop(j, turnedOff)
	}
	return j, nil
}

// baseEnv is the service's environment without what each command sets itself.
func baseEnv() []string {
	var out []string
	for _, kv := range os.Environ() {
		name, _, _ := strings.Cut(kv, "=")
		switch name {
		case "TMPDIR", "TERM", "LATCHKEY_COMMAND", "LATCHKEY_BIN", "LATCHKEY_JOB", "LATCHKEY_SCRATCH", "NOTIFY_SOCKET", "INVOCATION_ID", "JOURNAL_STREAM":
			continue
		}
		out = append(out, kv)
	}
	if !slices.ContainsFunc(out, func(kv string) bool { return strings.HasPrefix(kv, "PATH=") }) {
		out = append(out, "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin")
	}
	return out
}

// follow copies the terminal's output until it ends, or the job is held (HandOver).
func (s *Shell) follow(j *job) {
	read := make(chan struct{})
	j.read = read
	go func() {
		defer close(read)
		buf := make([]byte, 32<<10)
		for {
			n, err := j.pty.Read(buf)
			if n > 0 {
				_, _ = j.out.Write(buf[:n])
			}
			if err != nil {
				return
			}
		}
	}()
}

// finish finishes the job when its command ends. The end is the command's own process exiting, not the terminal
// closing: what it left in the background may hold the terminal open for ever (and is stopped by the cleanup).
func (s *Shell) finish(j *job) {
	awaitExit(j.pid)
	s.mu.Lock()
	for s.held != nil { // the next version finishes it, or this one if that doesn't start
		back := s.held
		s.mu.Unlock()
		<-back
		s.mu.Lock()
	}
	s.changing++
	read := j.read
	s.mu.Unlock()
	defer func() {
		s.mu.Lock()
		s.changing--
		s.mu.Unlock()
	}()
	exit := reap(j.pid)
	select { // the last output still on its way
	case <-read:
	case <-time.After(200 * time.Millisecond):
		// A leftover still holds the terminal.
	}
	_ = j.pty.Close()
	s.mu.Lock()
	j.exit, j.finished = exit, s.now()
	j.leaseUntil = j.finished.Add(j.keep)
	ran, tell := j.finished.Sub(j.started), s.onLong
	if ran < s.Long || j.stopped != "" { // the AI or the owner stopped it, and knows
		tell = nil
	}
	s.mu.Unlock()
	if tell != nil {
		go tell(agentproto.Finished(j.command, ran, exit))
	}
	if j.keep == 0 {
		s.cleanup(j)
	}
	close(j.done)
}

// cleanup stops what the job left running and deletes its scratch folder (FR-1032, FR-1033).
func (s *Shell) cleanup(j *job) {
	s.mu.Lock()
	if j.cleaned || s.held != nil {
		s.mu.Unlock()
		return
	}
	j.cleaned = true
	s.changing++
	s.mu.Unlock()
	defer func() {
		s.mu.Lock()
		s.changing--
		s.mu.Unlock()
	}()
	var parts []string
	switch {
	case j.group != "":
		n, err := s.groups.Kill(j.group)
		switch {
		case err != nil:
			parts = append(parts, fmt.Sprintf("stopped %d processes it left running, but %v", n, err))
		case n == 1:
			parts = append(parts, "stopped 1 process it left running")
		case n > 1:
			parts = append(parts, fmt.Sprintf("stopped %d processes it left running", n))
		default:
			parts = append(parts, "nothing was left running")
		}
	default:
		_ = syscall.Kill(-j.pid, syscall.SIGKILL) // its terminal's process group, at least
	}
	if err := os.RemoveAll(j.scratch); err == nil {
		parts = append(parts, "its scratch folder was deleted")
	}
	s.mu.Lock()
	j.leftover = strings.Join(parts, "; ")
	s.mu.Unlock()
}

// stop ends a running job: Ctrl-C to its terminal's process group, then forcibly.
func (s *Shell) stop(j *job, why string) {
	s.mu.Lock()
	if !j.finished.IsZero() || j.stopped != "" {
		s.mu.Unlock()
		return
	}
	j.stopped = why
	s.mu.Unlock()
	_ = syscall.Kill(-j.pid, syscall.SIGINT)
	go s.force(j)
}

// force stops a job that doesn't end within 2 seconds of being asked.
func (s *Shell) force(j *job) {
	select {
	case <-j.done:
	case <-time.After(2 * time.Second):
		if j.group != "" {
			_, _ = s.groups.Kill(j.group)
		}
		_ = syscall.Kill(-j.pid, syscall.SIGKILL)
	}
}

// reap takes the exit status of a command whose process ended: 128 and the signal's number for one that a signal ended.
func reap(pid int) int {
	var status syscall.WaitStatus
	for {
		_, err := syscall.Wait4(pid, &status, 0, nil)
		switch {
		case errors.Is(err, syscall.EINTR):
		case err != nil:
			return -1 // somebody else took it
		case status.Signaled():
			return 128 + int(status.Signal())
		default:
			return status.ExitStatus()
		}
	}
}

// StopAll stops every job and removes every leftover: Shell turned off, paused, or the program
// stopping (FR-310's and FR-326's rules).
func (s *Shell) StopAll(why string) {
	s.mu.Lock()
	jobs := make([]*job, 0, len(s.jobs))
	for _, j := range s.jobs {
		jobs = append(jobs, j)
	}
	s.mu.Unlock()
	for _, j := range jobs {
		s.stop(j, why)
	}
	for _, j := range jobs {
		select {
		case <-j.done:
		case <-time.After(5 * time.Second):
		}
		s.cleanup(j)
	}
}

// Close stops everything and the reaper.
func (s *Shell) Close() {
	select {
	case <-s.quit:
	default:
		close(s.quit)
	}
	s.StopAll("Latchkey stopped")
}

func (s *Shell) job(id string) *job {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.jobs[strings.TrimSpace(id)]
}

// wait waits for the job to finish, up to seconds, and reports.
func (s *Shell) wait(ctx context.Context, j *job, seconds int) tools.Result {
	select {
	case <-j.done:
	case <-time.After(time.Duration(seconds) * time.Second):
	case <-tools.WrapUp(ctx):
	case <-ctx.Done():
	}
	finished := false
	select {
	case <-j.done:
		finished = true
	default:
	}
	return s.answer(tools.Text(s.report(j, !finished)))
}

// report is the job's new output and what became of it.
func (s *Shell) report(j *job, running bool) string {
	text, before := j.out.unseen()
	var b strings.Builder
	b.WriteString(strings.TrimRight(ends(text, j.id, before), "\n"))
	if b.Len() > 0 {
		b.WriteString("\n")
	}
	prompt, refused := j.out.sudo()
	if prompt || refused {
		b.WriteString(SudoHint + "\n")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if running {
		fmt.Fprintf(&b, "(Still running as job %s. Check it with shell_check; type into it or stop it with shell_run and job.)", j.id)
		return b.String()
	}
	status := fmt.Sprintf("Exit status %d", j.exit)
	if j.stopped != "" {
		status = "Stopped (" + j.stopped + ")"
	}
	switch {
	case j.cleaned:
		fmt.Fprintf(&b, "(%s. %s.)", status, capitalize(j.leftover))
	case !j.leaseUntil.IsZero():
		n := 0
		if j.group != "" {
			n = s.groups.Count(j.group)
		}
		fmt.Fprintf(&b, "(%s. Kept until %s: %d processes still running and its scratch folder %s.)",
			status, j.leaseUntil.Format("15:04"), n, j.scratch)
	default:
		fmt.Fprintf(&b, "(%s.)", status)
	}
	return b.String()
}

func capitalize(s string) string {
	if s == "" {
		return "Nothing to clean up"
	}
	return strings.ToUpper(s[:1]) + s[1:]
}

func (s *Shell) check(ctx context.Context, a tools.Args) tools.Result {
	wait, err := a.Int("wait", 10, 0, maxWait)
	if err != nil {
		return s.answer(tools.Failf("%v", err))
	}
	if !a.Has("job") {
		return s.answer(tools.Text(s.list()))
	}
	id, _ := a.String("job")
	j := s.job(id)
	if j == nil {
		return s.answer(tools.Failf("No job %q; shell_check without job lists them.", id))
	}
	s.mu.Lock()
	if !j.finished.IsZero() && !j.cleaned && j.keep > 0 { // checking renews the lease (FR-314)
		j.leaseUntil = min64(s.now().Add(j.keep), j.finished.Add(maxKeep))
	}
	s.mu.Unlock()
	if a.Has("offset") || a.Has("length") {
		return s.answer(reread(j, a))
	}
	if wait == 0 {
		select {
		case <-j.done:
			return s.answer(tools.Text(s.report(j, false)))
		default:
			return s.answer(tools.Text(s.report(j, true)))
		}
	}
	return s.wait(ctx, j, wait)
}

// reread gives a part of a job's output, whatever was shown of it before (FR-305a).
func reread(j *job, a tools.Args) tools.Result {
	offset, err := a.Int("offset", 0, 0, 1<<31-1)
	if err != nil {
		return tools.Failf("%v", err)
	}
	length, err := a.Int("length", maxShown, 1, 1<<31-1)
	if err != nil {
		return tools.Failf("%v", err)
	}
	total, part, err := tools.Part(j.out.all(), offset, length, maxShown)
	if err != nil {
		return tools.Failf("The output of %s has %v.", j.id, err)
	}
	return tools.Text(fmt.Sprintf("The output of %s so far (%d characters), from character %d:\n\n%s", j.id, total, offset, part))
}

func min64(a, b time.Time) time.Time {
	if a.Before(b) {
		return a
	}
	return b
}

func (s *Shell) list() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	var lines []string
	for _, j := range s.jobs {
		state := "running since " + j.started.Format("15:04:05")
		switch {
		case !j.finished.IsZero() && !j.cleaned:
			state = fmt.Sprintf("finished (exit %d), leftovers kept until %s", j.exit, j.leaseUntil.Format("15:04"))
		case !j.finished.IsZero():
			state = fmt.Sprintf("finished at %s (exit %d)", j.finished.Format("15:04:05"), j.exit)
		}
		lines = append(lines, fmt.Sprintf("%s: %s — %s", j.id, oneLine(j.command), state))
	}
	if len(lines) == 0 {
		return "No jobs are running, kept, or finished in the last 10 minutes."
	}
	sort.Strings(lines)
	return strings.Join(lines, "\n")
}

func oneLine(s string) string {
	s = strings.Join(strings.Fields(s), " ")
	if r := []rune(s); len(r) > 80 {
		return string(r[:79]) + "…"
	}
	return s
}

// Footer names the commands running or kept, for the end of Shell's answers while there are any
// (FR-1032); "" when none.
func (s *Shell) Footer() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	var parts []string
	for _, j := range s.jobs {
		switch {
		case j.finished.IsZero():
			parts = append(parts, j.id+" running")
		case !j.cleaned:
			parts = append(parts, j.id+" kept until "+j.leaseUntil.Format("15:04"))
		}
	}
	if len(parts) == 0 {
		return ""
	}
	sort.Strings(parts)
	return "Commands: " + strings.Join(parts, ", ")
}

// Running is how many commands run.
func (s *Shell) Running() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	n := 0
	for _, j := range s.jobs {
		if j.finished.IsZero() {
			n++
		}
	}
	return n
}

// Busy is whether a restart would stop something: a command runs, or what one was asked to keep still does.
func (s *Shell) Busy() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.starting > 0 {
		return true
	}
	for _, j := range s.jobs {
		if j.finished.IsZero() || (!j.cleaned && j.group != "" && s.groups.Count(j.group) > 0) {
			return true
		}
	}
	return false
}

// answer adds Shell's warning when leftovers can't be stopped reliably.
func (s *Shell) answer(r tools.Result) tools.Result {
	if s.warn != "" {
		r.Content = append(r.Content, tools.Content{"type": "text", "text": "\n(" + s.warn + ")"})
	}
	return r
}

// reap ends leases and forgets old finished jobs.
func (s *Shell) reap() {
	t := time.NewTicker(10 * time.Second)
	defer t.Stop()
	for {
		select {
		case <-s.quit:
			return
		case <-t.C:
		}
		now := s.now()
		var due []*job
		s.mu.Lock()
		for id, j := range s.jobs {
			switch {
			case j.finished.IsZero():
			case !j.cleaned && now.After(j.leaseUntil):
				due = append(due, j)
			case j.cleaned && now.Sub(j.finished) > finishedKept && now.After(j.leaseUntil.Add(finishedKept)):
				delete(s.jobs, id)
			}
		}
		s.mu.Unlock()
		for _, j := range due {
			s.cleanup(j)
		}
	}
}

func newID() string {
	b := make([]byte, 5)
	_, _ = rand.Read(b)
	return "j" + strings.ToLower(base32.StdEncoding.WithPadding(base32.NoPadding).EncodeToString(b))
}
