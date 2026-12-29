//go:build !linux

package browser

import "os/exec"

// endWithLatchkey does nothing where the system can't: only the tests run there.
func endWithLatchkey(*exec.Cmd) {}
