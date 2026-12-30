//go:build !linux

package shell

import "os"

// awaitExit does nothing where commands can't be handed over: reap waits.
func awaitExit(int) {}

func terminal(f *os.File) (*os.File, error) { return f, nil }
