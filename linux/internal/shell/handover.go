package shell

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"syscall"
	"time"
)

// jobState is a job as the next version of the program gets it (ADR 0289).
type jobState struct {
	ID         string        `json:"id"`
	Command    string        `json:"command"`
	Folder     string        `json:"folder"`
	PID        int           `json:"pid"`
	Terminal   int           `json:"terminal"` // the open file of its terminal, while it runs
	Output     []byte        `json:"output"`
	Dropped    int           `json:"dropped"`
	Checked    int           `json:"checked"`
	Prompt     bool          `json:"prompt"`
	Refused    bool          `json:"refused"`
	Exit       int           `json:"exit"`
	Started    time.Time     `json:"started"`
	Finished   time.Time     `json:"finished"`
	Keep       time.Duration `json:"keep"`
	LeaseUntil time.Time     `json:"lease_until"`
	Scratch    string        `json:"scratch"`
	Group      string        `json:"group"`
	Cleaned    bool          `json:"cleaned"`
	Stopped    string        `json:"stopped"`
	Leftover   string        `json:"leftover"`
}

// HandOver holds every job still and gives what the next version needs to go on with them: their state, and the open
// files it must get. Commands run on; what they print waits in their terminals. back undoes it, for when the next
// version couldn't start.
func (s *Shell) HandOver() (state json.RawMessage, files []int, back func(), err error) {
	if err := s.hold(10 * time.Second); err != nil {
		return nil, nil, nil, err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	var jobs []jobState
	for _, j := range s.jobs {
		j.out.mu.Lock()
		st := jobState{
			ID: j.id, Command: j.command, Folder: j.folder, PID: j.pid, Output: j.out.data, Dropped: j.out.dropped, Checked: j.out.checked,
			Prompt: j.out.prompt, Refused: j.out.refused, Exit: j.exit, Started: j.started, Finished: j.finished, Keep: j.keep,
			LeaseUntil: j.leaseUntil, Scratch: j.scratch, Group: j.group, Cleaned: j.cleaned, Stopped: j.stopped, Leftover: j.leftover,
		}
		j.out.mu.Unlock()
		if j.finished.IsZero() {
			if st.Terminal, err = number(j.pty); err != nil {
				go s.release()
				return nil, nil, nil, err
			}
			files = append(files, st.Terminal)
		}
		jobs = append(jobs, st)
	}
	state, err = json.Marshal(jobs)
	if err != nil {
		go s.release()
		return nil, nil, nil, err
	}
	return state, files, s.release, nil
}

// number is the file's number. Fd would give it too, but have its reads block from then on.
func number(f *os.File) (n int, err error) {
	c, err := f.SyscallConn()
	if err != nil {
		return 0, err
	}
	err = c.Control(func(fd uintptr) { n = int(fd) })
	return n, err
}

// hold waits until no command is starting, finishing or being cleaned up, and lets none do so from then on. Then it
// stops reading the terminals.
func (s *Shell) hold(most time.Duration) error {
	for end := time.Now().Add(most); ; time.Sleep(10 * time.Millisecond) {
		s.mu.Lock()
		if s.held != nil {
			s.mu.Unlock()
			return errors.New("the commands are being handed over already")
		}
		if s.starting == 0 && s.changing == 0 {
			break
		}
		s.mu.Unlock()
		if time.Now().After(end) {
			return errors.New("a command is still starting or ending")
		}
	}
	s.held = make(chan struct{})
	var running []*job
	for _, j := range s.jobs {
		if j.finished.IsZero() {
			running = append(running, j)
		}
	}
	s.mu.Unlock()
	for _, j := range running {
		_ = j.pty.SetReadDeadline(time.Now())
	}
	for _, j := range running {
		<-j.read
	}
	return nil
}

// release undoes hold.
func (s *Shell) release() {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, j := range s.jobs {
		if j.finished.IsZero() {
			_ = j.pty.SetReadDeadline(time.Time{})
			s.follow(j)
		}
	}
	close(s.held)
	s.held = nil
}

// takeOver goes on with the jobs of the version before this one.
func (s *Shell) takeOver(state json.RawMessage) error {
	var jobs []jobState
	if err := json.Unmarshal(state, &jobs); err != nil {
		return fmt.Errorf("the commands handed over can't be read: %w", err)
	}
	var lost []error
	for _, st := range jobs {
		j := &job{
			id: st.ID, command: st.Command, folder: st.Folder, pid: st.PID, done: make(chan struct{}), exit: st.Exit,
			started: st.Started, finished: st.Finished, keep: st.Keep, leaseUntil: st.LeaseUntil, scratch: st.Scratch, group: st.Group,
			cleaned: st.Cleaned, stopped: st.Stopped, leftover: st.Leftover,
			out: &buffer{data: st.Output, dropped: st.Dropped, checked: st.Checked, prompt: st.Prompt, refused: st.Refused},
		}
		j.out.notify = func() { s.stop(j, stoppedAtSudo) }
		if !j.finished.IsZero() {
			s.jobs[j.id] = j
			close(j.done)
			continue
		}
		f, err := terminal(os.NewFile(uintptr(st.Terminal), "terminal of "+st.ID))
		if err != nil {
			lost = append(lost, fmt.Errorf("the terminal of %s can't be taken over: %w", st.ID, err))
			_ = syscall.Kill(-j.pid, syscall.SIGKILL)
			go reap(j.pid)
			continue
		}
		j.pty = f
		s.jobs[j.id] = j
		s.follow(j)
		go s.finish(j)
		if j.stopped != "" { // the version before this one was about to stop it forcibly
			go s.force(j)
		}
	}
	return errors.Join(lost...)
}
