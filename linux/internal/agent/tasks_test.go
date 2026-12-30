package agent

import (
	"context"
	"encoding/json"
	"log/slog"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/activity"
	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/shell"
	"github.com/tonimelisma/latchkey/linux/internal/tasks"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// A command that outlasts its call is answered with a task, which the relay can ask about until its result is there, and
// which waits while the owner has paused the AI's access.
// Validates: FR-1070, FR-1072, FR-1075
func TestALongCommandIsAnsweredWithATask(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	ws, got := relayFor(ctx, t)
	p := config.PathsFor(t.TempDir(), "", "", "")
	log, err := activity.Open(activity.Files{Dir: p.Activity, Old: p.ActivityV0})
	require.NoError(t, err)
	sh := shell.New(p)
	t.Cleanup(sh.Close)
	quiet := slog.New(slog.DiscardHandler)
	a := &Agent{
		Paths: p, Log: log, Shell: sh, Tasks: tasks.Open(p.Tasks, quiet, nil), Logger: quiet, running: map[string]context.CancelFunc{},
		toolset:  map[string]tools.Tool{"shell_run": sh.Tools()[0]},
		settings: config.Settings{DeviceID: "d1"},
	}
	assert.Contains(t, a.features(a.settings), agentproto.FeatureTasks)
	call := func(tool, args string, task bool) *agentproto.Result {
		t.Helper()
		a.call(ctx, &conn{ws: ws}, &agentproto.Call{ID: "call_A", Tool: tool, Arguments: json.RawMessage(args), DeadlineMS: 20000, Task: task})
		for {
			select {
			case m := <-got:
				if r, ok := m.(*agentproto.Result); ok {
					return r
				}
			case <-ctx.Done():
				t.Fatal("no answer")
			}
		}
	}
	const long = `{"command":"sleep 3; echo all done","wait":1}`
	assert.Nil(t, call("shell_run", long, false).Task, "only when the relay says that the app takes one")
	began := call("shell_run", long, true)
	require.NotNil(t, began.Task)
	assert.Contains(t, string(began.Content), "Still running", "the log and the owner see the plain answer")

	id := `{"task":"` + began.Task.ID + `"}`
	assert.Equal(t, agentproto.TaskWorking, call(agentproto.TaskGetTool, id, false).Task.Status)
	require.Eventually(t, func() bool {
		return call(agentproto.TaskGetTool, id, false).Task.Status == agentproto.TaskCompleted
	}, 10*time.Second, 100*time.Millisecond)

	a.settings.Paused = true
	paused := call(agentproto.TaskGetTool, id, false)
	assert.Equal(t, agentproto.TaskWorking, paused.Task.Status)
	assert.Contains(t, paused.Task.Message, "paused")
	assert.NotContains(t, string(paused.Content), "all done")
	a.settings.Paused = false
	assert.Contains(t, string(call(agentproto.TaskGetTool, id, false).Content), "all done")
	assert.Nil(t, call(agentproto.TaskGetTool, `{"task":"tNOPE"}`, false).Task)
}
