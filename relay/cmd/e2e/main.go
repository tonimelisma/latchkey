// Command e2e is spec 015's end-to-end checks:
//
//	e2e run -base <ref> [-runner linux|mac]   the checks the changed files select, on one runner
//	                            (`make -C relay e2e`, in a session and in CI; spec 016 FR-1610)
//	e2e pick -base <ref>        which checks the changed files select (FR-1500), without running them
//	e2e relay                  the relay's own tools through a private relay (FR-1501)
//	e2e mac -checks a,b         the Mac app's real tools on this Mac (a Mac made for it)
//	e2e linux [-claude] [-keep] the real Linux program installed in a Debian container (spec 010)
//	e2e browser [-open a,b]     the browser on a Linux server like that (docs/requirements/linux-browser.md)
//
// Run from relay/. Nothing here reaches anyone's real data: every relay is private to the run.
package main

import (
	"fmt"
	"os"
)

const usage = `usage: e2e run|pick|relay|mac|linux|browser ... (see the package comment)`

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, usage)
		os.Exit(2)
	}
	var err error
	args := os.Args[2:]
	switch os.Args[1] {
	case "run":
		err = runCmd(args)
	case "pick":
		err = pickCmd(args)
	case "relay":
		err = relayCmd(args)
	case "mac":
		err = macCmd(args)
	case "linux":
		err = linuxCmd(args)
	case "browser":
		err = browserCmd(args)
	default:
		fmt.Fprintln(os.Stderr, usage)
		os.Exit(2)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "FAIL:", err)
		os.Exit(1)
	}
}

func step(format string, args ...any) { fmt.Printf("• "+format+"\n", args...) }
