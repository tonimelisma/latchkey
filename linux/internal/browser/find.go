package browser

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"time"

	cdpbrowser "github.com/chromedp/cdproto/browser"
	"github.com/chromedp/cdproto/cdp"
	"github.com/chromedp/chromedp"
)

// errNoChromium says how to get one; the owner sees it from `latchkey browser on`, Claude when it was
// removed since.
var errNoChromium = errors.New("there is no Chromium or Google Chrome on this server that Latchkey can use. " +
	"On Debian: sudo apt install chromium. On Ubuntu, whose own chromium is a snap that can't open Latchkey's folder: Google Chrome's .deb package, from https://www.google.com/chrome")

// programs is where the system's packages put their commands. Not the PATH: the owner's shell and the
// service have different ones, and snaps are on it, which can't open the hidden folders of a home folder,
// where the profile is.
var programs = "/usr/bin"

// Installed lists the browsers of this server that Latchkey can use, the one it prefers first. The owner
// installs them and the system keeps them up to date; Latchkey only looks.
func Installed() ([]string, error) {
	var found, files []string
	for _, name := range []string{"google-chrome-stable", "google-chrome", "chromium"} {
		path, err := exec.LookPath(filepath.Join(programs, name))
		if err != nil {
			continue
		}
		file, err := filepath.EvalSymlinks(path) // Chrome has two names
		if err != nil || slices.Contains(files, file) {
			continue
		}
		found, files = append(found, path), append(files, file)
	}
	if len(found) == 0 {
		return nil, errNoChromium
	}
	return found, nil
}

// Check starts the browser at path once, with an empty profile, and ends it: an owner who turns the
// browser on learns at once that it can't start, for instance without its sandbox. It gives the version.
func Check(ctx context.Context, path string) (version string, err error) {
	profile, err := os.MkdirTemp("", "latchkey-browser-check-")
	if err != nil {
		return "", err
	}
	defer func() { _ = os.RemoveAll(profile) }()
	b := New(Options{Exec: path, Profile: profile})
	defer b.Close()
	root, err := b.running(ctx)
	if err != nil {
		return "", err
	}
	v, err := chromedp.CallBrowser(root, cdpbrowser.GetVersion, cdp.Empty{})
	if err != nil {
		return "", fmt.Errorf("%s started, but didn't answer: %w", path, err)
	}
	_, version, _ = strings.Cut(v.Product, "/") // Chrome/159.0.8154.112
	return version, nil
}

// build tells one version of the program from the next: a package update replaces the file.
type build struct {
	path string
	mod  time.Time
	size int64
}

func buildOf(path string) build {
	info, err := os.Stat(path)
	if err != nil {
		return build{path: path}
	}
	return build{path, info.ModTime(), info.Size()}
}
