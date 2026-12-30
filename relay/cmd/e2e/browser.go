// e2e browser is the end-to-end check of the browser on a Linux server
// (docs/requirements/linux-browser.md): a private relay on this computer and a Debian server with
// systemd, where the owner installs Latchkey with install.sh, then Chromium with apt, then turns the
// browser on. A real MCP client opens and uses pages through the relay, the server restarts, and its
// Chromium's sandbox is checked. A pretend Mac hands over sign-ins (logins.go).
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
	"regexp"
	"strings"
	"time"

	"github.com/tonimelisma/latchkey/relay/internal/e2erelay"
	"github.com/tonimelisma/latchkey/relay/internal/store"
)

type browserCheck struct {
	linuxCheck
	releaseURL string
	machine    string // the server to use, once the account has two
	policies   string // makes a server's own Chromium trust the shop's certificate
}

func browserCmd(args []string) error {
	fs := flag.NewFlagSet("browser", flag.ContinueOnError)
	open := fs.String("open", "", "also open these addresses, apart by commas, and print what the AI would see")
	if err := fs.Parse(args); err != nil {
		return err
	}
	c := &browserCheck{}
	err := c.run(*open)
	c.cleanup()
	if err != nil {
		return err
	}
	fmt.Println("PASS: the browser was turned on on a Linux server, opened and used pages, went on over an update, kept its sign-in over a restart, signed in with the Mac's passwords while the Mac was off, and forgot them when it was turned off.")
	return nil
}

// Validates: FR-1709, FR-1710, FR-1711, FR-1713, SC-1701
func (c *browserCheck) run(open string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Minute)
	c.defer_(cancel)
	c.ctx = ctx
	if _, err := docker(ctx, "info"); err != nil {
		return errors.New("docker isn't running")
	}
	var err error
	if c.dir, err = os.MkdirTemp("", "latchkey-e2e-browser-"); err != nil {
		return err
	}
	c.defer_(func() { _ = os.RemoveAll(c.dir) })
	o, err := newOwner(ctx, "check@example.com", "0.0.0.0:0")
	if err != nil {
		return err
	}
	c.defer_(o.close)
	user, err := o.relay.DB.UserByEmail(ctx, "check@example.com")
	if err != nil {
		return err
	}
	shop, err := newShop(ctx)
	if err != nil {
		return err
	}
	c.defer_(shop.close)
	if c.policies, err = shop.policies(c.dir); err != nil {
		return err
	}
	if c.releaseURL, err = c.release(); err != nil {
		return err
	}
	if err := c.server("homeserver"); err != nil {
		return err
	}
	if err := c.install(o, c.releaseURL, "homeserver", ""); err != nil {
		return err
	}
	before, err := c.waitLinuxOnline(o.relay.DB, o.relay.Server, user.ID, true)
	if err != nil {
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

	step("a server has no browser until its owner turns it on, which needs Chromium")
	if err := c.offers(false); err != nil {
		return err
	}
	if out, err := c.asOwner("latchkey browser on"); err == nil || !strings.Contains(out, "sudo apt install chromium") {
		return fmt.Errorf("latchkey browser on without Chromium: %v\n%s", err, out) //nolint:errorlint // err may be nil here
	}
	if out, err := docker(ctx, "exec", c.container, "sh", "-c", "! command -v chromium && ! command -v google-chrome"); err != nil {
		return fmt.Errorf("latchkey browser on installed a browser: %w\n%s", err, out)
	}
	if err := c.chromium(); err != nil {
		return err
	}
	step("turning the browser on; typing the code on the relay's page")
	out, err := c.approving(o, "homeserver", "latchkey browser on")
	if err != nil {
		return err
	}
	if !strings.Contains(out, "Your AI's browser here is /usr/bin/chromium, version ") {
		return fmt.Errorf("latchkey browser on didn't say which browser works:\n%s", out)
	}
	if err := c.replaced(o, user.ID, before.ID); err != nil {
		return err
	}
	if err := c.offers(true); err != nil {
		return err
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

	if err := c.update(site); err != nil {
		return err
	}

	step("the server restarts: still paired, still signed in")
	if _, err := docker(ctx, "restart", "-t", "30", c.container); err != nil {
		return err
	}
	if err := c.waitSystemd(); err != nil {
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
	if err := c.logins(o, shop); err != nil {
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

// update has the service go over to a newer version while a command runs, a call waits for it and a page is open.
//
// Validates: FR-1083, FR-1084
func (c *browserCheck) update(site string) error {
	step("a new version takes over while a command runs and a page is open")
	if _, err := c.use("browser_act", map[string]any{"action": "script", "code": "window.kept = 'still the same page'; 1"}); err != nil {
		return err
	}
	pid := func() (string, error) { return c.asOwner("systemctl show --property MainPID --value latchkey") }
	before, err := pid()
	if err != nil {
		return err
	}
	if err := c.build("latchkey-next", "1.0.0"); err != nil {
		return err
	}
	type answer struct {
		text string
		err  error
	}
	waiting := make(chan answer, 1)
	go func() {
		text, err := c.use("shell_run", map[string]any{"command": "echo begun; read -r color; echo \"it is $color\"; exit 7", "wait": 120})
		waiting <- answer{text, err}
	}()
	time.Sleep(2 * time.Second) // the command runs
	// As latchkey update leaves it, which takes signed releases only.
	if out, err := c.asOwner("cd ~/.local/lib/latchkey && cp latchkey latchkey.previous && curl -fsS -o next " + c.releaseURL + "/latchkey-next && chmod 755 next && mv next latchkey && " +
		`echo '{"version":"1.0.0","previous":"0.0.0-check"}' > ~/.local/share/latchkey/update.json && kill -USR1 ` + strings.TrimSpace(before)); err != nil {
		return fmt.Errorf("the new version: %w\n%s", err, out)
	}
	began := time.Now()
	var said answer
	select {
	case said = <-waiting:
	case <-time.After(30 * time.Second):
		return fmt.Errorf("the call that waited got no answer\n%s", c.journal())
	}
	job := regexp.MustCompile(`Still running as job (\w+)`).FindStringSubmatch(said.text)
	if said.err != nil || job == nil {
		return fmt.Errorf("the call that waited: %w %q\n%s", said.err, said.text, c.journal())
	}
	text, err := c.use("shell_run", map[string]any{"job": job[1], "input": "blue\n", "wait": 10})
	if err != nil || !strings.Contains(text, "it is blue") || !strings.Contains(text, "status 7") {
		return fmt.Errorf("the command after the update: %w %q\n%s", err, text, c.journal())
	}
	step("the first call to the new version was answered %s after the old one was told", time.Since(began).Round(time.Millisecond))
	if text, err = c.use("browser_act", map[string]any{"action": "script", "code": "window.kept"}); err != nil || !strings.Contains(text, "still the same page") {
		return fmt.Errorf("the page after the update: %w %q\n%s", err, text, c.journal())
	}
	if text, err = c.use("shell_run", map[string]any{"command": "sleep 0.1 & latchkey version"}); err != nil || !strings.Contains(text, "latchkey 1.0.0") {
		return fmt.Errorf("the version after the update: %w %q", err, text)
	}
	after, err := pid()
	if err != nil || after != before {
		return fmt.Errorf("systemd's process was %s and is %s: %w\n%s", before, after, err, c.journal())
	}
	if text, err = c.use("browser_look", map[string]any{"url": site}); err != nil || !strings.Contains(text, "Signed in as sam") {
		return fmt.Errorf("opening a page after the update: %w %q\n%s", err, text, c.journal())
	}
	return nil
}

// server starts a server that reaches the shop.
func (c *browserCheck) server(name string) error {
	return c.startServer(name, "--shm-size", "512m", "--add-host", "www."+shopSite+":host-gateway", "--add-host", "login."+shopSite+":host-gateway")
}

// chromium installs it as docs/how-it-works.md says.
func (c *browserCheck) chromium() error {
	step("installing Debian's Chromium")
	if _, err := docker(c.ctx, "exec", "-e", "DEBIAN_FRONTEND=noninteractive", c.container, "sh", "-c",
		"apt-get update -qq && apt-get install -y -qq chromium && mkdir -p /etc/chromium/policies"); err != nil {
		return err
	}
	_, err := docker(c.ctx, "cp", c.policies, c.container+":/etc/chromium/policies")
	return err
}

// offers checks the tool list, waiting for the service to follow the setting: Shell and Files stay, and
// the browser's five tools come or go.
func (c *browserCheck) offers(browser bool) error {
	want := 0
	if browser {
		want = 5
	}
	var names []string
	for range 100 {
		tools, err := c.tools()
		if err != nil {
			return err
		}
		names = names[:0]
		found := 0
		for name := range tools {
			names = append(names, name)
			if strings.HasPrefix(name, "browser_") || strings.HasPrefix(name, "logins_") {
				found++
			}
		}
		if found == want && tools["shell_run"] != nil && tools["files_read"] != nil {
			return nil
		}
		time.Sleep(200 * time.Millisecond)
	}
	return fmt.Errorf("with the browser on = %v, the server offers %v", browser, names)
}

// replaced waits until the approval's new pairing is the account's only machine, under its own name.
func (c *browserCheck) replaced(o *owner, userID, before string) error {
	var last []store.Device
	for range 100 {
		devices, err := o.relay.DB.ActiveDevices(c.ctx, userID)
		if err != nil {
			return err
		}
		if len(devices) == 1 && devices[0].ID != before && devices[0].Name == "homeserver" && o.relay.Server.Hub.Online(devices[0].ID) {
			return nil
		}
		last = devices
		time.Sleep(200 * time.Millisecond)
	}
	return fmt.Errorf("the account's machines after turning the browser on: %+v\n%s", last, c.journal())
}

func (c *browserCheck) journal() string {
	logs, _ := docker(c.ctx, "exec", c.container, "journalctl", "-u", "latchkey", "--no-pager", "-n", "60")
	return "the server's log:\n" + logs
}

// use calls a tool that must succeed.
func (c *browserCheck) use(tool string, args map[string]any) (string, error) {
	if c.machine != "" {
		args["machine"] = c.machine
	}
	text, isErr, err := c.call(tool, args)
	if err == nil && isErr {
		err = fmt.Errorf("%s: %s\n%s", tool, text, c.journal())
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
