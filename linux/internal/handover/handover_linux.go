package handover

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strconv"
	"syscall"

	"golang.org/x/sys/unix"
)

// variable names the open file with the state, for the program that takes over.
const variable = "LATCHKEY_HANDOVER"

// To replaces this program with the one at path, which gets the state and the open files with the numbers in keep. It
// returns only when that failed, and everything is as before then.
func To(path string, s State, keep []int) error {
	s.Format = Format
	data, err := json.Marshal(s)
	if err != nil {
		return err
	}
	fd, err := unix.MemfdCreate("latchkey-handover", unix.MFD_CLOEXEC)
	if err != nil {
		return fmt.Errorf("no file for the state: %w", err)
	}
	f := os.NewFile(uintptr(fd), "latchkey-handover")
	defer func() { _ = f.Close() }()
	if _, err := f.Write(data); err != nil {
		return err
	}
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		return err
	}
	// No program started meanwhile may get these files.
	syscall.ForkLock.Lock()
	defer syscall.ForkLock.Unlock()
	keep = append([]int{fd}, keep...)
	defer func() {
		for _, k := range keep {
			unix.CloseOnExec(k)
		}
	}()
	for _, k := range keep {
		if _, err := unix.FcntlInt(uintptr(k), unix.F_SETFD, 0); err != nil {
			return fmt.Errorf("an open file can't be handed over: %w", err)
		}
	}
	env := append(os.Environ(), variable+"="+strconv.Itoa(fd))
	return fmt.Errorf("%s didn't start: %w", path, syscall.Exec(path, append([]string{path}, os.Args[1:]...), env)) //nolint:gosec // Latchkey's own program
}

// Taken is what the version before this one handed over; nil at an ordinary start. Call it before any program is
// started: until the files are taken, each would get them.
func Taken() (*State, error) {
	v := os.Getenv(variable)
	if v == "" {
		return nil, nil
	}
	_ = os.Unsetenv(variable)
	fd, err := strconv.Atoi(v)
	if err != nil {
		return nil, fmt.Errorf("the state handed over has no file: %w", err)
	}
	unix.CloseOnExec(fd)
	f := os.NewFile(uintptr(fd), "latchkey-handover")
	defer func() { _ = f.Close() }()
	s := &State{}
	if err := json.NewDecoder(f).Decode(s); err != nil {
		return nil, fmt.Errorf("the state handed over can't be read: %w", err)
	}
	if s.Format != Format {
		return nil, fmt.Errorf("the state handed over has format %d, not %d", s.Format, Format)
	}
	return s, nil
}
