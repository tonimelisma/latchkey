// e2e browser is the browser container's end-to-end check (docs/requirements/linux-browser.md): a
// private relay on this computer and the real image, started the way an owner starts it and paired
// with the code it prints. A real MCP client then opens and uses pages through the relay, the
// container is replaced by a new one on the same volume, and its Chromium's sandbox is checked. A
// pretend Mac hands over sign-ins (logins.go).
// Docker must be running.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/tonimelisma/latchkey/relay/internal/e2erelay"
	"github.com/tonimelisma/latchkey/relay/internal/store"
)

type browserCheck struct {
	linuxCheck
	image, volume, relay string
	machine              string // the container to use, once the account has two
	seccomp, policies    string // Docker's profile for the container; its Chromium's extra certificate
}

func browserCmd(args []string) error {
	fs := flag.NewFlagSet("browser", flag.ContinueOnError)
	image := fs.String("image", "", "check this image instead of building one")
	open := fs.String("open", "", "also open these addresses, apart by commas, and print what Claude would see")
	if err := fs.Parse(args); err != nil {
		return err
	}
	c := &browserCheck{image: *image}
	err := c.run(*open)
	c.cleanup()
	if err != nil {
		return err
	}
	fmt.Println("PASS: the browser container paired, opened and used pages, kept its sign-in in a new container, and signed in with the Mac's passwords while the Mac was off.")
	return nil
}

// Validates: FR-1709, FR-1710, FR-1711, SC-1701
func (c *browserCheck) run(open string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Minute)
	c.defer_(cancel)
	c.ctx = ctx
	if _, err := docker(ctx, "info"); err != nil {
		return errors.New("docker isn't running")
	}
	repo, err := filepath.Abs("..")
	if err != nil {
		return err
	}
	if c.image == "" {
		c.image = "latchkey-browser-check"
		step("building the image")
		if _, err := docker(ctx, "build", "-q", "-t", c.image, "-f", filepath.Join(repo, "linux", "browser", "Dockerfile"), repo); err != nil {
			return err
		}
	}
	o, err := newOwner(ctx, "check@example.com", "0.0.0.0:0")
	if err != nil {
		return err
	}
	c.defer_(o.close)
	c.relay = strings.Replace(o.relay.Base, "://localhost:", "://host.docker.internal:", 1)
	user, err := o.relay.DB.UserByEmail(ctx, "check@example.com")
	if err != nil {
		return err
	}
	c.volume = fmt.Sprintf("latchkey-e2e-browser-%d", os.Getpid())
	c.defer_(func() { _, _ = docker(context.Background(), "volume", "rm", "-f", c.volume) })

	c.seccomp = filepath.Join(repo, "linux", "browser", "seccomp.json")
	shop, err := newShop(ctx)
	if err != nil {
		return err
	}
	c.defer_(shop.close)
	if c.policies, err = shop.policies(o.dir); err != nil {
		return err
	}

	step("starting the container; typing the code it prints on the relay's page")
	if err := c.start("first"); err != nil {
		return err
	}
	code, err := c.code()
	if err != nil {
		return err
	}
	if err := o.browser.LinkCode(o.relay.Base, code, "Browser"); err != nil {
		return err
	}
	if _, err := c.waitLinuxOnline(o.relay.DB, o.relay.Server, user.ID, true); err != nil {
		return err
	}
	token, err := o.browser.Token(ctx, o.relay.Base)
	if err != nil {
		return err
	}
	if c.cs, err = e2erelay.MCPClient(ctx, o.relay.Base, token, "e2e-browser"); err != nil {
		return err
	}
	c.defer_(func() { _ = c.cs.Close() })

	step("it offers the browser, and neither Shell nor Files")
	tools, err := c.tools()
	if err != nil {
		return err
	}
	for _, name := range []string{"browser_look", "browser_act", "logins_find", "logins_fill"} {
		if tools[name] == nil {
			return fmt.Errorf("no %s in the tool list", name)
		}
	}
	for name := range tools {
		if strings.HasPrefix(name, "shell_") || strings.HasPrefix(name, "files_") {
			return fmt.Errorf("the browser container offers %s", name)
		}
	}

	site, err := c.site()
	if err != nil {
		return err
	}
	step("signing in with a form in another site's frame")
	text, err := c.use("browser_look", map[string]any{"url": site})
	if err != nil {
		return err
	}
	field := regexp.MustCompile(`\[(f\d+e\d+)\] [^\n]*User name`).FindStringSubmatch(text)
	if field == nil {
		return fmt.Errorf("no field in the frame:\n%s", text)
	}
	if text, err = c.use("browser_act", map[string]any{"action": "type", "ref": field[1], "text": "sam", "submit": true}); err != nil {
		return err
	}
	if !strings.Contains(text, "Signed in as sam") {
		return fmt.Errorf("not signed in:\n%s", text)
	}

	step("Chromium's own sandbox is on")
	if err := c.sandboxed(); err != nil {
		return err
	}

	step("a new container on the same volume: still paired, still signed in")
	if _, err := docker(ctx, "stop", "-t", "20", c.container); err != nil {
		return err
	}
	if err := c.waitOffline(o, user.ID); err != nil {
		return err
	}
	if err := c.start("second"); err != nil {
		return err
	}
	if _, err := c.waitLinuxOnline(o.relay.DB, o.relay.Server, user.ID, true); err != nil {
		return err
	}
	if text, err = c.use("browser_look", map[string]any{"url": site}); err != nil {
		return err
	}
	if !strings.Contains(text, "Signed in as sam") {
		return fmt.Errorf("the sign-in was lost:\n%s", text)
	}
	if err := c.logins(o, user.ID, shop); err != nil {
		return err
	}
	for _, address := range strings.FieldsFunc(open, func(r rune) bool { return r == ',' }) {
		text, _, err := c.call("browser_look", map[string]any{"url": address, "machine": c.machine})
		if err != nil {
			return err
		}
		step("%s: %d characters, %d elements\n%s", address, len(text), strings.Count(text, "\n["), indent(text[:min(len(text), 700)]))
	}
	return nil
}

// start runs a container as docs/linux-browser.md says, with what reaches the check's own relay.
func (c *browserCheck) start(which string) error {
	c.container = fmt.Sprintf("latchkey-e2e-browser-%s-%d", which, os.Getpid())
	name := c.container
	c.defer_(func() { _, _ = docker(context.Background(), "rm", "-f", name) })
	if _, err := docker(c.ctx, "create", "--name", name, "--security-opt", "seccomp="+c.seccomp, "--cap-drop", "ALL",
		"--security-opt", "no-new-privileges", "-v", c.volume+":/home/latchkey", "-e", "LATCHKEY_RELAY="+c.relay,
		"-e", "LATCHKEY_TEST_INSECURE_RELAY=1", "--add-host", "host.docker.internal:host-gateway",
		"--add-host", "www."+shopSite+":host-gateway", "--add-host", "login."+shopSite+":host-gateway", c.image); err != nil {
		return err
	}
	if _, err := docker(c.ctx, "cp", c.policies, name+":/etc/chromium/policies"); err != nil {
		return err
	}
	_, err := docker(c.ctx, "start", name)
	return err
}

func (c *browserCheck) code() (string, error) {
	form := regexp.MustCompile(`\b[BCDFGHJKLMNPQRSTVWXZ]{4}-[BCDFGHJKLMNPQRSTVWXZ]{4}\b`)
	for range 100 {
		logs, _ := docker(c.ctx, "logs", c.container)
		if m := form.FindString(logs); m != "" {
			return m, nil
		}
		time.Sleep(200 * time.Millisecond)
	}
	logs, _ := docker(c.ctx, "logs", c.container)
	return "", fmt.Errorf("the container printed no code:\n%s", logs)
}

// use calls a tool that must succeed.
func (c *browserCheck) use(tool string, args map[string]any) (string, error) {
	if c.machine != "" {
		args["machine"] = c.machine
	}
	text, isErr, err := c.call(tool, args)
	if err == nil && isErr {
		logs, _ := docker(c.ctx, "logs", c.container)
		err = fmt.Errorf("%s: %s\nthe container's log:\n%s", tool, text, logs)
	}
	return text, err
}

// site serves a page whose sign-in form is in a frame of another site: the same server, by its
// address instead of its name. The sign-in is a cookie that ends with the browser.
func (c *browserCheck) site() (string, error) {
	gateway, err := docker(c.ctx, "exec", c.container, "sh", "-c", "getent ahostsv4 host.docker.internal | head -1 | cut -d' ' -f1")
	if err != nil {
		return "", err
	}
	l, err := (&net.ListenConfig{}).Listen(c.ctx, "tcp", "0.0.0.0:0")
	if err != nil {
		return "", err
	}
	port := l.Addr().(*net.TCPAddr).Port
	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		if k, err := r.Cookie("user"); err == nil && k.Value == "sam" {
			_, _ = io.WriteString(w, "<title>Home</title><p>Signed in as sam</p>")
			return
		}
		_, _ = fmt.Fprintf(w, `<title>Sign in</title><iframe width=400 height=300 src="http://%s:%d/form"></iframe>`, strings.TrimSpace(gateway), port)
	})
	mux.HandleFunc("GET /form", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		_, _ = fmt.Fprintf(w, `<form action="http://host.docker.internal:%d/in" target="_top"><input name=user aria-label="User name"></form>`, port)
	})
	mux.HandleFunc("GET /in", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Set-Cookie", "user=sam; Path=/; HttpOnly")
		w.Header().Set("Location", "/")
		w.WriteHeader(http.StatusSeeOther)
	})
	s := &http.Server{Handler: mux, ReadHeaderTimeout: 10 * time.Second}
	go func() { _ = s.Serve(l) }()
	c.defer_(func() { _ = s.Close() })
	return fmt.Sprintf("http://host.docker.internal:%d/", port), nil
}

// sandboxed checks that every page's process is in a process namespace of its own, which only
// Chromium's sandbox makes, and that nothing turned the sandbox off. (The brackets keep the search
// from finding its own command line.)
func (c *browserCheck) sandboxed() error {
	out, err := exec.CommandContext(c.ctx, "docker", "exec", c.container, "sh", "-c", //nolint:gosec // docker exec in the check's own container
		`for p in /proc/[0-9]*; do a=$(tr '\0' ' ' < $p/cmdline 2>/dev/null); case "$a" in *--no-sandbo[x]*) echo OFF;; *--type=rendere[r]*) echo "renderer $(grep NSpid $p/status)";; esac; done`).Output()
	if err != nil {
		return err
	}
	renderers := 0
	for line := range strings.Lines(string(out)) {
		if strings.HasPrefix(line, "OFF") || len(strings.Fields(line)) < 4 { // renderer NSpid: outer inner
			return fmt.Errorf("a page runs without Chromium's sandbox:\n%s", out)
		}
		renderers++
	}
	if renderers == 0 {
		return errors.New("no page's process was found")
	}
	return nil
}

func (c *browserCheck) waitOffline(o *owner, userID string) error {
	for range 100 {
		devices, err := o.relay.DB.ActiveDevices(c.ctx, userID)
		if err != nil {
			return err
		}
		if !slices.ContainsFunc(devices, func(d store.Device) bool { return d.Kind == store.KindLinux && o.relay.Server.Hub.Online(d.ID) }) {
			return nil
		}
		time.Sleep(100 * time.Millisecond)
	}
	return errors.New("the stopped container is still online")
}
