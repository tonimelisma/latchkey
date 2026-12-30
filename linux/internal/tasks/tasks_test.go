package tasks

import (
	"log/slog"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// work is something that goes on until it is told to end.
func work(says string, failed bool) (*tools.Ongoing, chan struct{}) {
	done := make(chan struct{})
	return &tools.Ongoing{
		About: "It goes on.", Done: done, Stop: func() { close(done) },
		Result: func() tools.Result { r := tools.Text(says); r.IsError = failed; return r },
	}, done
}

func status(s *Store, id string) string { return s.Get("d1", id).Task.Status }

// Validates: FR-1073
func TestATasksResultIsKeptADayAlsoAcrossARestart(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "tasks")
	s := Open(dir, slog.Default(), nil)
	w, done := work("exit status 3", true)
	began := time.Now().Add(-30 * time.Second)
	task, err := s.Begin("d1", "shell_run", began, w)
	require.NoError(t, err)
	assert.Equal(t, agentproto.TaskWorking, task.Status)
	assert.Equal(t, "It goes on.", task.Message)
	assert.WithinDuration(t, began, task.CreatedAt, 0)
	assert.True(t, task.KeptUntil.IsZero())
	assert.Equal(t, agentproto.TaskWorking, status(s, task.ID))
	info, err := os.Stat(filepath.Join(dir, task.ID+".json"))
	require.NoError(t, err, "on the disk before the app hears of it")
	assert.Equal(t, os.FileMode(0o600), info.Mode().Perm())
	assert.Nil(t, s.Get("d2", task.ID).Task, "another pairing's task isn't there")

	close(done)
	s.Settle(5 * time.Second)
	for _, now := range []*Store{s, Open(dir, slog.Default(), nil)} {
		got := now.Get("d1", task.ID)
		require.NotNil(t, got.Task)
		assert.Equal(t, agentproto.TaskCompleted, got.Task.Status)
		assert.Equal(t, Kept, got.Task.KeptUntil.Sub(got.Task.UpdatedAt))
		assert.True(t, got.IsError)
		assert.Equal(t, "exit status 3", got.Content[0]["text"])
	}

	s.Now = func() time.Time { return time.Now().Add(Kept + time.Minute) }
	gone := s.Get("d1", task.ID)
	assert.Nil(t, gone.Task)
	assert.True(t, gone.IsError)
	left, err := os.ReadDir(dir)
	require.NoError(t, err)
	assert.Empty(t, left)
}

// Validates: FR-1074
func TestATaskThatARestartCutOffSaysSo(t *testing.T) {
	dir := t.TempDir()
	w, _ := work("never", false)
	w.Left = "It is in births.jsonl."
	task, err := Open(dir, slog.Default(), nil).Begin("d1", "shell_run", time.Now(), w)
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(dir, "half.tmp"), []byte("{"), 0o600))
	got := Open(dir, slog.Default(), nil).Get("d1", task.ID)
	require.NotNil(t, got.Task)
	assert.Equal(t, agentproto.TaskCompleted, got.Task.Status)
	assert.True(t, got.IsError)
	assert.Contains(t, got.Content[0]["text"], "Latchkey stopped on this server while this ran")
	assert.Contains(t, got.Content[0]["text"], "It is in births.jsonl.")
}

// Validates: FR-1082
func TestATaskSaysHowFarItIs(t *testing.T) {
	s := Open(t.TempDir(), slog.Default(), nil)
	w, done := work("all", false)
	far := "1 of 3"
	w.Now = func() string { return far }
	task, err := s.Begin("d1", "browser_act", time.Now(), w)
	require.NoError(t, err)
	assert.Equal(t, "1 of 3", s.Get("d1", task.ID).Task.Message)
	far = "2 of 3"
	assert.Equal(t, "2 of 3", s.Get("d1", task.ID).Task.Message)
	close(done)
	s.Settle(5 * time.Second)
	assert.Empty(t, s.Get("d1", task.ID).Task.Message)
}

// Validates: FR-1072
func TestACancelledTaskStops(t *testing.T) {
	s := Open(t.TempDir(), slog.Default(), nil)
	var told string
	s.Ended = func(_, tool, status string, _ time.Duration) { told = tool + " " + status }
	w, _ := work("half", false)
	task, err := s.Begin("d1", "shell_run", time.Now(), w)
	require.NoError(t, err)
	require.NotNil(t, s.Cancel("d1", task.ID).Task)
	s.Settle(5 * time.Second)
	got := s.Get("d1", task.ID)
	assert.Equal(t, agentproto.TaskCancelled, got.Task.Status)
	assert.Empty(t, got.Content)
	assert.Equal(t, "shell_run cancelled", told)
	require.NotNil(t, s.Cancel("d1", task.ID).Task, "again changes nothing")
	assert.Nil(t, s.Cancel("d1", "t"+"nope").Task)
}
