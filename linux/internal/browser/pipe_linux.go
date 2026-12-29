package browser

import (
	"os/exec"
	"syscall"
)

// endWithLatchkey has Chromium killed when Latchkey is, as chromedp does when it isn't given a function of ours.
func endWithLatchkey(cmd *exec.Cmd) {
	if cmd.SysProcAttr == nil {
		cmd.SysProcAttr = &syscall.SysProcAttr{}
	}
	cmd.SysProcAttr.Pdeathsig = syscall.SIGKILL
}
