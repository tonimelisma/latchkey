package agent

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/activity"
	"github.com/tonimelisma/latchkey/linux/internal/browser"
	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/files"
	"github.com/tonimelisma/latchkey/linux/internal/shell"
)

// The browser's tools are offered only where the setting is on and there is a browser.
// Validates: FR-1709
func TestTheBrowserIsOfferedOnlyWhereItIsOn(t *testing.T) {
	p := config.PathsFor(t.TempDir(), "", "", "")
	log, err := activity.Open(activity.Files{Dir: p.Activity, Old: p.ActivityV0})
	require.NoError(t, err)
	sh := shell.New(p)
	t.Cleanup(sh.Close)
	a := &Agent{Paths: p, Log: log, Shell: sh, Files: files.New(p), Browser: browser.New(browser.Options{Profile: p.Browser})}
	off := config.Settings{Shell: config.Off, Files: config.FilesOff, Browser: config.Off}
	on := off
	on.Browser = config.On
	assert.Equal(t, []string{"latchkey_log"}, sortedKeys(a.toolsFor(off)))
	assert.Equal(t, []string{"browser_act", "browser_look", "latchkey_log"}, sortedKeys(a.toolsFor(on)))
	a.Browser = nil
	assert.Equal(t, []string{"latchkey_log"}, sortedKeys(a.toolsFor(on)))
}
