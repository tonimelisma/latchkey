package agent

import (
	"context"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/shell"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

// Pausing, like turning Shell off, closes Shell's own switch, so no command starts afterwards,
// whatever a call read before; resuming opens it again.
// Validates: FR-1034
func TestPauseRefusesCommands(t *testing.T) {
	p := config.PathsFor(t.TempDir(), "", "", "")
	sh := shell.New(p)
	t.Cleanup(sh.Close)
	run := sh.Tools()[0]
	say := func() string {
		var out string
		for _, c := range run.Run(context.Background(), tools.Args{"command": "echo ran-it"}).Content {
			if s, ok := c["text"].(string); ok {
				out += s
			}
		}
		return out
	}
	enableShell(sh, config.Settings{Shell: config.On, Files: config.FilesWrite, Paused: true})
	out := say()
	assert.Contains(t, out, "the server's owner paused Claude's access")
	assert.NotContains(t, out, "ran-it\n")
	enableShell(sh, config.Settings{Shell: config.Off, Files: config.FilesWrite})
	assert.NotContains(t, say(), "ran-it\n")
	enableShell(sh, config.Settings{Shell: config.On, Files: config.FilesWrite})
	require.Contains(t, say(), "ran-it\n")
}
