package browser

import (
	"context"
	"os/exec"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"time"
)

// identity is what a headed Chrome on this platform and version would say about itself.
// Headless Chrome otherwise reports HeadlessChrome in its user agent, and an unconfigured
// 800x600 screen, neither of which a normal browser has.
type identity struct {
	brand      string
	version    string
	major      int
	userAgent  string
	screenInfo bool
}

const (
	screenSize   = "1920x1080"
	windowWidth  = 1280
	windowHeight = 900
)

var versionPattern = regexp.MustCompile(`(?i)(Google Chrome|Chromium|Chrome)(?: for Testing)?\s+([0-9]+)(?:\.[0-9]+)*`)

// identify reads the browser's own version. A program that does not answer (for example a test
// stand-in) gets no compatibility identity rather than an invented version.
func identify(program string) identity {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, program, "--version").Output()
	if err != nil {
		return identity{}
	}
	m := versionPattern.FindStringSubmatch(strings.TrimSpace(string(out)))
	if m == nil {
		return identity{}
	}
	major, err := strconv.Atoi(m[2])
	if err != nil || major < 1 {
		return identity{}
	}
	id := identity{brand: m[1], version: m[2], major: major, screenInfo: major >= 142}
	if strings.EqualFold(m[1], "Chromium") {
		id.brand = "Chromium"
	} else {
		id.brand = "Google Chrome"
	}
	id.userAgent = headedUserAgent(major)
	return id
}

// headedUserAgent is Chrome's reduced desktop User-Agent for the platform this build runs on.
// It is generated from the installed browser's major version, never pinned across updates.
func headedUserAgent(major int) string {
	platform := "X11; Linux x86_64"
	switch runtime.GOOS {
	case "darwin":
		platform = "Macintosh; Intel Mac OS X 10_15_7"
	case "linux":
		if runtime.GOARCH == "arm64" {
			platform = "X11; Linux aarch64"
		}
	}
	return "Mozilla/5.0 (" + platform + ") AppleWebKit/537.36 (KHTML, like Gecko) Chrome/" +
		strconv.Itoa(major) + ".0.0.0 Safari/537.36"
}

// screenInfo is the argument for Chrome's supported headless virtual-screen model (Chrome 142+).
// A normal desktop monitor has a panel, so the work area reserves space at the bottom.
func (id identity) screenInfoArg() string {
	if !id.screenInfo {
		return ""
	}
	return "{" + screenSize + " workAreaBottom=32 isInternal=false}"
}
