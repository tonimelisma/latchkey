package agent

import (
	"encoding/json"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/tonimelisma/latchkey/linux/internal/activity"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// A running call has a mark on disk: a file with what its log entry needs, written before the
// call runs and removed once the entry is in the log. One left at a start was running when the
// program was killed, and is recorded then (FR-1050a; the Mac's CallMarks).

const markSuffix = ".json"

// markID is a call id that is safe as a file's name; the relay makes them (agentproto.NewCallID).
var markID = regexp.MustCompile(`^[A-Za-z0-9_]{1,100}$`)

func (a *Agent) markFile(callID string) string {
	return filepath.Join(a.Paths.Running, callID+markSuffix)
}

// mark writes the call's mark. One that can't be written is only logged: a call never fails for
// its log.
func (a *Agent) mark(m *agentproto.Call, start time.Time) {
	if !markID.MatchString(m.ID) {
		a.Logger.Warn("a call's id can't name its mark")
		return
	}
	data, err := json.Marshal(activity.Entry{
		At: start, Kind: "call", CallID: m.ID, Tool: m.Tool, Client: m.Client, Origin: m.Origin, Arguments: m.Arguments,
	})
	if err == nil {
		err = os.MkdirAll(a.Paths.Running, 0o700)
	}
	// Written under another name and then given its own, so a mark is whole or isn't there.
	tmp := a.markFile(m.ID) + ".new"
	if err == nil {
		err = os.WriteFile(tmp, data, 0o600)
	}
	if err == nil {
		err = os.Rename(tmp, a.markFile(m.ID))
	}
	if err != nil {
		a.Logger.Warn("a call's mark couldn't be written", "call", m.ID, "err", err)
	}
}

func (a *Agent) unmark(callID string) {
	if markID.MatchString(callID) {
		_ = os.Remove(a.markFile(callID))
	}
}

// recordCutOff records the calls that were running when the program last stopped without
// answering them, at the time they started, never one the log already has. It takes the marks
// that are there now, before this run's own calls make any, and goes on by itself, since reading
// a long log can take minutes (ADR 0287); the channel closes once it is done.
func (a *Agent) recordCutOff() <-chan struct{} {
	done := make(chan struct{})
	files, err := os.ReadDir(a.Paths.Running)
	if err != nil || len(files) == 0 {
		close(done)
		return done
	}
	go func() {
		defer close(done)
		a.recordMarks(files)
	}()
	return done
}

func (a *Agent) recordMarks(files []os.DirEntry) {
	left := map[string]activity.Entry{} // by the mark's path
	var from time.Time
	for _, f := range files {
		path := filepath.Join(a.Paths.Running, f.Name())
		id, isMark := strings.CutSuffix(f.Name(), markSuffix)
		var e activity.Entry
		data, err := os.ReadFile(path) //nolint:gosec // the program's own file, in its data folder
		if !isMark || err != nil || json.Unmarshal(data, &e) != nil || e.CallID != id || e.Kind != "call" || e.At.IsZero() {
			_ = os.Remove(path) // a half-written mark, or none of ours
			continue
		}
		left[path] = e
		if from.IsZero() || e.At.Before(from) {
			from = e.At
		}
	}
	if len(left) == 0 {
		return
	}
	began := time.Now()
	// A call is logged when it ends, so the days before the first mark's can't have it.
	calls, _, err := a.Log.Files().Calls(from.UTC().Truncate(24*time.Hour), time.Time{})
	if err != nil {
		a.Log.Problem("app", "Calls cut off when Latchkey stopped couldn't be recorded: the log can't be read")
		return // the marks stay for the next start
	}
	logged := map[string]bool{}
	for _, e := range calls {
		logged[e.CallID] = true
	}
	recorded := 0
	for path, e := range left {
		if !logged[e.CallID] {
			res := tools.Failf("Latchkey stopped while this was running (it was killed, or the server restarted), so the AI got no answer from this server. It may not have finished.").Encode(e.CallID)
			e.Result, e.IsError = res.Content, true
			if a.Log.Add(e) != nil {
				continue // the mark stays for the next start
			}
			recorded++
		}
		_ = os.Remove(path)
	}
	a.Log.Event("app", "Looked for %d calls that were running when Latchkey last stopped, in %d seconds, and recorded %d",
		len(left), int(time.Since(began).Seconds()), recorded)
}
