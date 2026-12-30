// Package tasks keeps work that outlasted its call, a command or a script in a page, and its result until
// the app has fetched it (ADR 0280). Each task is a file, written before the app hears of it, so one that a
// restart cut off is still known afterwards, and says so.
package tasks

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

const (
	// Kept is how long a result waits for the app after the work's end: an app that was off for a night still
	// gets it. Claude's documentation asks for an hour at least.
	Kept   = 24 * time.Hour
	suffix = ".json"
	// cutOff is the result of work that a stop of the program ended without one.
	cutOff = "Latchkey stopped on this server while this ran, which ended it. Part of it may have been done, and what it had shown by then is lost. Look at what is there before running it again."
)

var validID = regexp.MustCompile(`^t[0-9A-Z]{26}$`)

// record is a task as its file has it.
type record struct {
	Device  string          `json:"device"` // the pairing it belongs to: another one may be another account's
	Tool    string          `json:"tool"`
	Task    agentproto.Task `json:"task"`
	Content json.RawMessage `json:"content,omitempty"`
	IsError bool            `json:"is_error,omitempty"`
	Left    string          `json:"left,omitempty"`    // what is there even if a stop of the program cuts the work off
	Ref     string          `json:"ref,omitempty"`     // the work's, for the version after an update
	Stopped bool            `json:"stopped,omitempty"` // the app asked to stop it
	work    *tools.Ongoing  // nil once it ended
}

// Store is the tasks of this machine.
type Store struct {
	dir    string
	logger *slog.Logger
	// Ended is told of each task that ends, for the log; set before any task begins, or nil.
	Ended func(id, tool, status string, took time.Duration)
	Now   func() time.Time

	mu      sync.Mutex
	records map[string]*record
	follows sync.WaitGroup
}

// Open reads the tasks an earlier run left. The ones that were still working then ended with it, except those whose work
// resume still knows by its reference: it was handed over in an update. resume may be nil.
func Open(dir string, logger *slog.Logger, resume func(ref string) *tools.Ongoing) *Store {
	s := &Store{dir: dir, logger: logger, Now: time.Now, records: map[string]*record{}}
	files, err := os.ReadDir(dir)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		logger.Error("tasks not read", "err", err)
	}
	for _, f := range files {
		path := filepath.Join(dir, f.Name())
		id, isTask := strings.CutSuffix(f.Name(), suffix)
		if !isTask || !validID.MatchString(id) {
			_ = os.Remove(path) // half written
			continue
		}
		r := &record{}
		data, err := os.ReadFile(path) //nolint:gosec // Latchkey's own folder
		if err == nil {
			err = json.Unmarshal(data, r)
		}
		if err != nil || r.Task.ID != id {
			logger.Error("a task's file couldn't be read, so it is forgotten", "task", id, "err", err)
			_ = os.Remove(path)
			continue
		}
		s.records[id] = r
		if r.Task.Status == agentproto.TaskWorking {
			if r.Ref != "" && resume != nil {
				if r.work = resume(r.Ref); r.work != nil {
					s.follow(r)
					continue
				}
			}
			s.end(r, tools.Failf("%s", strings.TrimSpace(cutOff+" "+r.Left)))
		}
	}
	s.prune()
	return s
}

// Begin makes a task of the work. An error means that it couldn't be kept, and the app gets the plain answer.
func (s *Store) Begin(device, tool string, began time.Time, work *tools.Ongoing) (*agentproto.Task, error) {
	now := s.Now().UTC()
	r := &record{Device: device, Tool: tool, Left: work.Left, Ref: work.Ref, work: work, Task: agentproto.Task{
		ID: "t" + rand.Text(), Status: agentproto.TaskWorking, Message: work.About, CreatedAt: began.UTC(), UpdatedAt: now,
	}}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.prune()
	if err := s.save(r); err != nil {
		return nil, err
	}
	s.records[r.Task.ID] = r
	s.follow(r)
	task := r.Task
	return &task, nil
}

// follow ends the task with its work.
func (s *Store) follow(r *record) {
	work := r.work
	s.follows.Add(1)
	go func() {
		defer s.follows.Done()
		<-work.Done
		res := work.Result()
		s.mu.Lock()
		defer s.mu.Unlock()
		s.end(r, res)
	}()
}

// HandOver writes down what the next version of the program needs to follow the tasks, and lets none change until back
// is called, for when that version couldn't start.
func (s *Store) HandOver() (back func()) {
	s.mu.Lock()
	for id, r := range s.records {
		if r.work == nil {
			continue
		}
		if err := s.save(r); err != nil {
			s.logger.Error("a task couldn't be saved for the next version", "task", id, "err", err)
		}
	}
	return s.mu.Unlock
}

// end notes the work's result. s.mu is held, or nobody else has s yet.
func (s *Store) end(r *record, res tools.Result) {
	enc := res.Encode("")
	now := s.Now().UTC()
	r.work = nil
	r.Content, r.IsError = enc.Content, enc.IsError
	r.Task.Status, r.Task.Message = agentproto.TaskCompleted, ""
	if r.Stopped {
		r.Task.Status = agentproto.TaskCancelled
	}
	r.Task.UpdatedAt, r.Task.KeptUntil = now, now.Add(Kept)
	if err := s.save(r); err != nil {
		s.logger.Error("a task's result couldn't be saved, so a restart would lose it", "task", r.Task.ID, "err", err)
	}
	if s.Ended != nil {
		s.Ended(r.Task.ID, r.Tool, r.Task.Status, now.Sub(r.Task.CreatedAt))
	}
}

// Get is the task as it is now, with its result once it is completed.
func (s *Store) Get(device, id string) tools.Result {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.prune()
	r := s.records[id]
	if r == nil || r.Device != device {
		return unknown(id)
	}
	if r.work != nil && r.work.Asked != nil {
		r.work.Asked()
	}
	res := r.result()
	if r.work != nil && r.work.Now != nil {
		res.Task.Message = r.work.Now()
	}
	return res
}

// Cancel asks the work to stop. What it had shown by then is in the task's last state.
func (s *Store) Cancel(device, id string) tools.Result {
	s.mu.Lock()
	r := s.records[id]
	if r == nil || r.Device != device {
		s.mu.Unlock()
		return unknown(id)
	}
	work := r.work
	if work != nil {
		r.Stopped = true
	}
	res := r.result()
	s.mu.Unlock()
	if work != nil {
		work.Stop() // not under the lock: it can take a moment
	}
	return res
}

// Settle gives the results of work that just ended a moment to be saved, before the program ends.
func (s *Store) Settle(most time.Duration) {
	done := make(chan struct{})
	go func() { s.follows.Wait(); close(done) }()
	select {
	case <-done:
	case <-time.After(most):
	}
}

func (r *record) result() tools.Result {
	task := r.Task
	res := tools.Result{Content: []tools.Content{}, Task: &task}
	if task.Status == agentproto.TaskCompleted {
		if err := json.Unmarshal(r.Content, &res.Content); err != nil {
			res = tools.Failf("The result couldn't be read: %v", err)
			res.Task = &task
			return res
		}
		res.IsError = r.IsError
	}
	return res
}

func unknown(id string) tools.Result {
	return tools.Failf("No task %q: it is another machine's, or ended more than %d hours ago.", id, int(Kept.Hours()))
}

// prune forgets the tasks nobody has to ask about any more.
func (s *Store) prune() {
	now := s.Now()
	for id, r := range s.records {
		if r.Task.Status != agentproto.TaskWorking && now.After(r.Task.KeptUntil) {
			delete(s.records, id)
			if err := os.Remove(s.file(id)); err != nil && !errors.Is(err, os.ErrNotExist) {
				s.logger.Warn("an old task's file couldn't be removed", "task", id, "err", err)
			}
		}
	}
}

func (s *Store) file(id string) string { return filepath.Join(s.dir, id+suffix) }

func (s *Store) save(r *record) error {
	data, err := json.Marshal(r)
	if err != nil {
		return fmt.Errorf("the task couldn't be written: %w", err)
	}
	if err := os.MkdirAll(s.dir, 0o700); err != nil {
		return err
	}
	return config.WriteAtomic(s.file(r.Task.ID), data, 0o600)
}
