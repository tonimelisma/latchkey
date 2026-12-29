package shell_test

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/shell"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

type env struct {
	t     *testing.T
	sh    *shell.Shell
	paths config.Paths
	run   tools.Tool
	check tools.Tool
}

func setup(t *testing.T) *env {
	t.Helper()
	home := t.TempDir()
	p := config.PathsFor(home, "", "", "")
	sh := shell.New(p)
	t.Cleanup(sh.Close)
	ts := sh.Tools()
	require.Len(t, ts, 2)
	return &env{t: t, sh: sh, paths: p, run: ts[0], check: ts[1]}
}

func text(r tools.Result) string {
	var b strings.Builder
	for _, c := range r.Content {
		if s, ok := c["text"].(string); ok {
			b.WriteString(s)
		}
	}
	return b.String()
}

func (e *env) do(tool tools.Tool, args tools.Args) string {
	e.t.Helper()
	return text(tool.Run(context.Background(), args))
}

var jobRE = regexp.MustCompile(`job (j[a-z2-7]+)`)

// Validates: FR-302, FR-1030
// A problem report (2026-12-02): a job of 5 to 10 minutes took 10 to 20 shell_check calls, since
// a wait was at most 30 s. A wait of up to 3 minutes is taken as asked, and each tool's deadline
// leaves the answer room within the relay's cap.
func TestShellWaitsUpToThreeMinutes(t *testing.T) {
	e := setup(t)
	for _, tool := range []tools.Tool{e.run, e.check} {
		d := agentproto.ToolDeadline(tool.Def)
		assert.GreaterOrEqual(t, d, 3*time.Minute+10*time.Second, tool.Def.Name)
		assert.Less(t, d, agentproto.MaxDeadline+time.Millisecond, tool.Def.Name)
	}
	out := e.do(e.run, tools.Args{"command": "echo hi", "wait": 180})
	assert.Contains(t, out, "hi")
	out = e.do(e.run, tools.Args{"command": "sleep 2; echo done", "wait": 1})
	m := jobRE.FindStringSubmatch(out)
	require.NotNil(t, m, out)
	out = e.do(e.check, tools.Args{"job": m[1], "wait": 180})
	assert.Contains(t, out, "done")
	out = e.do(e.run, tools.Args{"command": "echo hi", "wait": 181})
	assert.Contains(t, out, "180", "a wait over 3 minutes is refused with the limit")
}

// Validates: FR-1030, FR-1033
func TestRunAndFinish(t *testing.T) {
	e := setup(t)
	out := e.do(e.run, tools.Args{"command": `printf '\033[31mred\033[0m\n'; echo "tmp=$TMPDIR"; echo "scratch=$LATCHKEY_SCRATCH"; pwd; exit 3`})
	assert.Contains(t, out, "red\n", "colour codes removed")
	assert.NotContains(t, out, "\033")
	assert.Regexp(t, `tmp=`+regexp.QuoteMeta(e.paths.Jobs)+`/j[a-z2-7]+\n`, out, "its own scratch folder")
	assert.Contains(t, out, e.paths.Home+"\n", "runs in the home folder by default")
	assert.Contains(t, out, "(Exit status 3.")
	assert.Contains(t, strings.ToLower(out), "its scratch folder was deleted")
	m := regexp.MustCompile(`tmp=(\S+)`).FindStringSubmatch(out)
	require.NotNil(t, m)
	assert.NoDirExists(t, m[1])

	require.NoError(t, os.MkdirAll(filepath.Join(e.paths.Home, "proj"), 0o755))
	out = e.do(e.run, tools.Args{"command": "pwd", "folder": "~/proj"})
	assert.Contains(t, out, filepath.Join(e.paths.Home, "proj"))
	out = e.do(e.run, tools.Args{"command": "pwd", "folder": "/nowhere"})
	assert.Contains(t, out, "doesn't exist")
	out = e.do(e.run, tools.Args{})
	assert.Contains(t, out, "Give a command.")
}

// Validates: FR-1030
func TestJobsKeepRunningAndTakeInput(t *testing.T) {
	e := setup(t)
	out := e.do(e.run, tools.Args{"command": `echo started; read -r answer; echo "you said $answer"; sleep 30`, "wait": 1})
	assert.Contains(t, out, "started")
	m := jobRE.FindStringSubmatch(out)
	require.NotNil(t, m, out)
	id := m[1]
	assert.Contains(t, e.sh.Footer(), id+" running", "running commands are named")

	out = e.do(e.run, tools.Args{"job": id, "input": "yes"})
	assert.Contains(t, out, "you said yes")
	assert.NotContains(t, out, "started", "only new output")

	list := e.do(e.check, tools.Args{})
	assert.Contains(t, list, id+": echo started;")

	out = e.do(e.run, tools.Args{"job": id, "stop": true})
	assert.Contains(t, out, "Stopped (stopped by the AI)")
	assert.Empty(t, e.sh.Footer())
	out = e.do(e.check, tools.Args{"job": id, "wait": 0})
	assert.Contains(t, out, "Stopped")
	out = e.do(e.check, tools.Args{"job": "jnope"})
	assert.Contains(t, out, `No job "jnope"`)
}

// Validates: FR-1030
func TestCheckWaitsForTheEnd(t *testing.T) {
	e := setup(t)
	out := e.do(e.run, tools.Args{"command": "sleep 2; echo done", "wait": 1})
	id := jobRE.FindStringSubmatch(out)[1]
	start := time.Now()
	out = e.do(e.check, tools.Args{"job": id, "wait": 10})
	assert.Less(t, time.Since(start), 5*time.Second)
	assert.Contains(t, out, "done")
	assert.Contains(t, out, "(Exit status 0.")
}

// Validates: FR-1032
func TestKeptLeftoversHaveALease(t *testing.T) {
	e := setup(t)
	out := e.do(e.run, tools.Args{"command": "echo hi", "keep_minutes": 5})
	assert.Contains(t, out, "Kept until ")
	assert.Contains(t, out, "its scratch folder "+e.paths.Jobs)
	assert.Contains(t, e.sh.Footer(), "kept until")
	e.sh.StopAll("test")
	assert.Empty(t, e.sh.Footer(), "turning Shell off removes kept leftovers too")
}

// A command runs in bash as a login shell, in a terminal, so programs that ask questions behave
// as in a terminal (spec 004 FR-304's rule on the server).
// Validates: FR-1030
func TestCommandsRunInALoginShellInATerminal(t *testing.T) {
	e := setup(t)
	out := e.do(e.run, tools.Args{"command": `shopt -q login_shell && echo login; [ -t 0 ] && [ -t 1 ] && echo terminal`})
	assert.Contains(t, out, "login\n")
	assert.Contains(t, out, "terminal\n")
}

// At most 32 commands run at once, however many calls arrive together; the next is refused with
// what to do (spec 004 FR-312's rule on the server).
// Validates: FR-1030
func TestAtMost32CommandsRunAtOnce(t *testing.T) {
	e := setup(t)
	// Each call returns as soon as its command has started: its context ends at once.
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	results := make(chan string, 40)
	for range 40 {
		go func() { results <- text(e.run.Run(ctx, tools.Args{"command": "sleep 60"})) }()
	}
	refused := 0
	for range 40 {
		if strings.Contains(<-results, "32 commands are running, the most at once; wait for one to finish or stop one") {
			refused++
		}
	}
	assert.Equal(t, 8, refused, "32 started, the other 8 refused")
	e.sh.StopAll("test")
	out := e.do(e.run, tools.Args{"command": "echo room again"})
	assert.Contains(t, out, "room again\n")
}

// With Shell switched off, no command starts, whatever a call read before (security review,
// 2026-10-31).
// Validates: FR-1034
func TestSwitchedOffRefusesCommands(t *testing.T) {
	e := setup(t)
	e.sh.SetEnabled(false, "the server's owner turned Shell off")
	out := e.do(e.run, tools.Args{"command": "echo should-not-run"})
	assert.Contains(t, out, "the server's owner turned Shell off")
	assert.NotContains(t, out, "should-not-run\n")
	e.sh.SetEnabled(true, "")
	out = e.do(e.run, tools.Args{"command": "echo runs"})
	assert.Contains(t, out, "runs\n")
}

// sudo never waits for a password: the wrapper runs it with -n, and the answer says how the
// owner can allow it (FR-1031). -k makes sudo ignore cached credentials, so a password is always
// needed here; nothing runs as root.
// Validates: FR-1031
func TestSudoAnswersAtOnce(t *testing.T) {
	if _, err := os.Stat("/usr/bin/sudo"); err != nil {
		t.Skip("no sudo here")
	}
	if exec.CommandContext(context.Background(), "/usr/bin/sudo", "-n", "true").Run() == nil {
		t.Skip("this user has passwordless sudo, so sudo never needs a password here")
	}
	e := setup(t)
	start := time.Now()
	out := e.do(e.run, tools.Args{"command": "sudo -k true", "wait": 20})
	assert.Less(t, time.Since(start), 10*time.Second, "never waits for a password")
	assert.Contains(t, out, "password is required")
	assert.Contains(t, out, shell.SudoHint)
	wrapper, err := os.ReadFile(filepath.Join(e.paths.Bin, "sudo"))
	require.NoError(t, err)
	assert.Contains(t, string(wrapper), "-n \"$@\"")
}

// Validates: FR-1037
func TestTheEndOfALongCommandIsTold(t *testing.T) {
	e := setup(t)
	told := make(chan *agentproto.CommandFinished, 4)
	e.sh.OnLong(func(m *agentproto.CommandFinished) { told <- m })
	e.sh.Long = 500 * time.Millisecond
	e.do(e.run, tools.Args{"command": "true # quick"})
	e.do(e.run, tools.Args{"command": "sleep 1; exit 3\n# more", "wait": 10})
	select {
	case m := <-told:
		assert.Equal(t, "sleep 1; exit 3…", m.Command)
		assert.Equal(t, 3, m.Exit)
		assert.Equal(t, 1, m.Seconds)
	case <-time.After(5 * time.Second):
		t.Fatal("nobody was told")
	}
	job := jobRE.FindStringSubmatch(e.do(e.run, tools.Args{"command": "sleep 60", "wait": 1}))
	require.Len(t, job, 2)
	e.do(e.run, tools.Args{"job": job[1], "stop": true})
	select {
	case m := <-told:
		t.Fatalf("told of a command that was stopped, or was quick: %v", m)
	case <-time.After(500 * time.Millisecond):
	}
}

// Validates: FR-1061
func TestShellIsBusyWhileACommandRuns(t *testing.T) {
	e := setup(t)
	assert.False(t, e.sh.Busy())
	id := jobRE.FindStringSubmatch(e.do(e.run, tools.Args{"command": "sleep 60", "wait": 1}))
	require.Len(t, id, 2)
	assert.True(t, e.sh.Busy())
	e.do(e.run, tools.Args{"job": id[1], "stop": true})
	assert.Eventually(t, func() bool { return !e.sh.Busy() }, 10*time.Second, 20*time.Millisecond)
}

// A command that outlasts its wait can go on as a task: its end is told with all its newest output.
// Validates: FR-1070
func TestACommandThatOutlastsItsWaitCanBeATask(t *testing.T) {
	e := setup(t)
	r := e.run.Run(context.Background(), tools.Args{"command": "echo first; sleep 2; echo last; exit 3", "wait": 1})
	require.NotNil(t, r.Goes)
	job := jobRE.FindStringSubmatch(text(r))
	require.Len(t, job, 2)
	assert.Contains(t, r.Goes.About, job[1])
	e.do(e.check, tools.Args{"job": job[1], "wait": 1})
	select {
	case <-r.Goes.Done:
	case <-time.After(10 * time.Second):
		t.Fatal("it never ended")
	}
	said := text(r.Goes.Result())
	assert.Regexp(t, `(?s)first.*last`, said, "also what a check showed on the way")
	assert.Contains(t, said, "3")

	assert.Nil(t, e.run.Run(context.Background(), tools.Args{"command": "true", "wait": 10}).Goes, "one that ended has its result")

	r = e.run.Run(context.Background(), tools.Args{"command": "sleep 60", "wait": 1})
	r.Goes.Stop()
	select {
	case <-r.Goes.Done:
	case <-time.After(10 * time.Second):
		t.Fatal("it wasn't stopped")
	}
}

// Without a wait the answer comes after half a minute, as shell_run's description says; it was three minutes on a server.
// Validates: FR-1030
func TestTheWaitIsHalfAMinuteUnlessAsked(t *testing.T) {
	t.Parallel()
	e := setup(t)
	began := time.Now()
	e.do(e.run, tools.Args{"command": "sleep 45"})
	assert.InDelta(t, 30, time.Since(began).Seconds(), 5)
}
