package shell_test

import (
	"context"
	"encoding/json"
	"log/slog"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/handover"
	"github.com/tonimelisma/latchkey/linux/internal/shell"
	"github.com/tonimelisma/latchkey/linux/internal/tasks"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

// The versions of an update, played by this test program: the first starts commands and replaces itself with the
// second, which looks at them.
const (
	playVersion = "LATCHKEY_TEST_PLAY" // the home folder of the versions
	playStep    = "LATCHKEY_TEST_STEP"
)

func TestMain(m *testing.M) {
	if home := os.Getenv(playVersion); home != "" {
		os.Exit(play(home))
	}
	os.Exit(m.Run())
}

func play(home string) int {
	p := config.PathsFor(home, "", "", "")
	logger := slog.New(slog.NewTextHandler(os.Stderr, nil))
	say := func(name, text string) { _ = os.WriteFile(filepath.Join(home, name), []byte(text), 0o600) }
	handed, err := handover.Taken()
	if err != nil {
		say("error", err.Error())
		return 1
	}
	if handed != nil {
		sh, err := shell.Resume(p, handed.Shell)
		if err != nil {
			say("error", err.Error())
			return 1
		}
		defer sh.Close()
		kept := tasks.Open(p.Tasks, logger, sh.Ongoing)
		run, check := sh.Tools()[0], sh.Tools()[1]
		ask := func(args tools.Args) string { return text(check.Run(context.Background(), args)) }
		tell := func(args tools.Args) string { return text(run.Run(context.Background(), args)) }
		ids := strings.Fields(os.Getenv(playStep))
		say("running", ask(tools.Args{"job": ids[0], "wait": 0}))
		say("ended", ask(tools.Args{"job": ids[1], "wait": 0}))
		say("exited", ask(tools.Args{"job": ids[2], "wait": 10}))
		say("answered", tell(tools.Args{"job": ids[0], "input": "blue\n", "wait": 10}))
		for end := time.Now().Add(5 * time.Second); kept.Get("d1", ids[3]).Task.Status == "working" && time.Now().Before(end); {
			time.Sleep(10 * time.Millisecond)
		}
		say("task", kept.Get("d1", ids[3]).Task.Status+": "+text(kept.Get("d1", ids[3])))
		stopped := tell(tools.Args{"job": ids[4], "stop": true, "wait": 10})
		say("stopped", stopped)
		say("done", "")
		return 0
	}
	sh := shell.New(p)
	kept := tasks.Open(p.Tasks, logger, nil)
	run := sh.Tools()[0]
	start := func(command string) (string, tools.Result) {
		r := run.Run(context.Background(), tools.Args{"command": command, "wait": 1})
		m := jobRE.FindStringSubmatch(text(r))
		if m == nil {
			say("error", text(r))
			os.Exit(1)
		}
		return m[1], r
	}
	asks, _ := start(`echo before; read -p "color? " c; echo "got $c"; exit 7`)
	ended, _ := start("sleep 1.2; echo finished; exit 5")
	exits, res := start(`sleep 2.5; echo late; exit 3`)
	task, err := kept.Begin("d1", "shell_run", time.Now(), res.Goes)
	if err != nil {
		say("error", err.Error())
		return 1
	}
	sleeps, _ := start("sleep 300")
	state, keep, back, err := sh.HandOver()
	if err != nil {
		say("error", err.Error())
		return 1
	}
	kept.HandOver()
	time.Sleep(time.Second) // the third command ends while nobody looks after it
	_ = os.Setenv(playStep, strings.Join([]string{asks, ended, exits, task.ID, sleeps}, " "))
	err = handover.To(os.Args[0], handover.State{From: "0.1.0", Shell: state}, keep)
	back()
	say("error", err.Error())
	return 1
}

// An update restarted the program, which stopped every running command: it waited for them for up to a day, and one
// that never ended was stopped then.
//
// Validates: FR-1083
func TestAnUpdateLeavesCommandsRunning(t *testing.T) {
	home := t.TempDir()
	cmd := exec.CommandContext(t.Context(), os.Args[0])
	cmd.Env = append(os.Environ(), playVersion+"="+home)
	out, err := cmd.CombinedOutput()
	read := func(name string) string {
		data, _ := os.ReadFile(filepath.Join(home, name))
		return string(data)
	}
	require.NoError(t, err, "%s\n%s", read("error"), out)
	assert.Regexp(t, "(?s)finished.*status 5", read("ended"))
	assert.Contains(t, read("running"), "Still running")
	assert.Contains(t, read("answered"), "got blue")
	assert.Contains(t, read("answered"), "status 7")
	assert.Contains(t, read("exited"), "status 3")
	assert.Regexp(t, "(?s)^completed: .*late.*status 3", read("task"), "it ended while the versions changed")
	assert.Contains(t, read("stopped"), "Stopped (stopped by the AI)")
}

// Validates: FR-1083
func TestCommandsGoOnWhenTheNewVersionDoesntStart(t *testing.T) {
	e := setup(t)
	out := e.do(e.run, tools.Args{"command": `read c; echo "got $c"; exit 4`, "wait": 1})
	id := jobRE.FindStringSubmatch(out)[1]
	state, keep, back, err := e.sh.HandOver()
	require.NoError(t, err)
	assert.True(t, json.Valid(state))
	assert.Len(t, keep, 1)
	assert.Contains(t, e.do(e.run, tools.Args{"command": "echo hi"}), "new version")
	require.Error(t, handover.To(filepath.Join(t.TempDir(), "missing"), handover.State{Shell: state}, keep))
	back()
	assert.Contains(t, e.do(e.run, tools.Args{"job": id, "input": "red\n", "wait": 10}), "got red")
	assert.Contains(t, e.do(e.run, tools.Args{"command": "echo hi"}), "hi")
}
