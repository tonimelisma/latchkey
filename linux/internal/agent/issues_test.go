package agent

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/activity"
	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/shell"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// Regression for commands_line_under_every_answer
// Validates: FR-1032
func TestOnlyShellAnswersNameTheCommands(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join("..", "..", "..", "fixtures", "issues", "commands-line-under-every-answer", "calls.json"))
	require.NoError(t, err)
	var calls []struct {
		Tool      string          `json:"tool"`
		Arguments json.RawMessage `json:"arguments"`
	}
	require.NoError(t, json.Unmarshal(raw, &calls))

	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	ws, got := relayFor(ctx, t)
	p := config.PathsFor(t.TempDir(), "", "", "")
	log, err := activity.Open(activity.Files{Dir: p.Activity, Old: p.ActivityV0})
	require.NoError(t, err)
	sh := shell.New(p)
	t.Cleanup(sh.Close)
	enableShell(sh, config.Settings{Shell: config.On, Files: config.FilesWrite})
	toolset := map[string]tools.Tool{"read_page": {Run: func(context.Context, tools.Args) tools.Result {
		return tools.Result{Content: []tools.Content{{"type": "text", "text": "The page."}}}
	}}}
	for _, tool := range sh.Tools() {
		toolset[tool.Def.Name] = tool
	}
	a := &Agent{Paths: p, Log: log, Shell: sh, Logger: slog.New(slog.DiscardHandler), running: map[string]context.CancelFunc{}, toolset: toolset}
	for i, c := range calls {
		a.call(ctx, &conn{ws: ws}, &agentproto.Call{ID: fmt.Sprintf("call_%d", i), Tool: c.Tool, Arguments: c.Arguments, DeadlineMS: 30000})
		var answer string
		for answer == "" {
			select {
			case m := <-got:
				if res, ok := m.(*agentproto.Result); ok {
					answer = string(res.Content)
				}
			case <-ctx.Done():
				t.Fatal("no answer to " + c.Tool)
			}
		}
		footer := sh.Footer()
		require.NotEmpty(t, footer, "the first command's leftovers are kept")
		if c.Tool == "read_page" {
			assert.NotContains(t, answer, footer, c.Tool)
			assert.Contains(t, answer, "The page.")
		} else {
			assert.Contains(t, answer, footer, c.Tool)
		}
	}
}
