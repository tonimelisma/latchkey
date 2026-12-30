// Package agent is the Linux program's connection to the relay (agent-protocol.md; spec 010 plan
// D8): it dials out only (Constitution I), signs the challenge, offers the tools the server's
// settings turn on, answers calls, sends its state every 15 seconds, follows setting changes at
// once, and reconnects on its own.
package agent

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"time"

	"github.com/coder/websocket"
	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/tonimelisma/latchkey/linux/internal/activity"
	"github.com/tonimelisma/latchkey/linux/internal/browser"
	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/devicekey"
	"github.com/tonimelisma/latchkey/linux/internal/files"
	"github.com/tonimelisma/latchkey/linux/internal/latchkeylog"
	"github.com/tonimelisma/latchkey/linux/internal/logins"
	"github.com/tonimelisma/latchkey/linux/internal/shell"
	"github.com/tonimelisma/latchkey/linux/internal/tasks"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// Agent runs the connection.
type Agent struct {
	Paths   config.Paths
	Version string
	Logger  *slog.Logger
	Log     *activity.Log
	Shell   *shell.Shell
	Files   *files.Files
	Browser *browser.Browser // its tools are offered while the setting is on; nil in tests
	Tasks   *tasks.Store     // what outlasted its call; nil in tests: then no app gets a task
	Logins  *logins.Store    // the owner's sign-ins, sent by their Mac while the browser is on; nil in tests
	// OnWelcome is called after each welcome (the updater marks a new version good).
	OnWelcome func()
	// Stopping reports whether the whole system is shutting down, for goodbye's reason.
	Stopping func() bool
	// Updating reports whether the program ends for another version of it to start, though nothing said so to Run
	// (the service is restarted after latchkey update); nil: it never does.
	Updating func() bool
	// SettingsEvery is how often settings.json is read again (default 1 s).
	SettingsEvery time.Duration

	mu       sync.Mutex
	settings config.Settings
	toolset  map[string]tools.Tool
	running  map[string]context.CancelFunc // call id → cancel
	moving   map[string]moving             // the running transfers of whole files, by call id

	cutOffs     <-chan struct{} // closed once an earlier run's cut off calls are recorded; nil in tests that don't Run
	lastProblem string          // the last reason recorded by once, "" after a connection
}

// ErrUpdating, as the cause that ends Run, says that another version of the program is installed and starts next.
var ErrUpdating = errors.New("restarting as another version")

// ErrHandingOver is the same, and that version takes over the commands: Run leaves them running.
var ErrHandingOver = errors.New("handing over to another version")

// How long the end for an update waits for the calls that run.
const (
	finishMost   = 30 * time.Second // longer than most take
	finishInStop = 12 * time.Second // when systemd stops the service, which it kills after 20 s
)

// ErrNotPaired: no device ID or key yet; `latchkey install` pairs.
var ErrNotPaired = errors.New("this server isn't paired yet; run latchkey install")

// closeError is how the relay ended a connection.
type closeError struct {
	code   websocket.StatusCode
	reason string
}

func (e closeError) Error() string {
	return fmt.Sprintf("closed by the relay (%d %s)", e.code, e.reason)
}

// nextBackoff is the wait after one of d: doubled, at most 10 s (FR-004a). Short, because the relay
// restarts for every update and the server is unreachable until its next attempt.
func nextBackoff(d time.Duration) time.Duration { return min(d*2, 10*time.Second) }

// Run keeps the server connected until ctx ends, then says goodbye.
func (a *Agent) Run(ctx context.Context) error {
	if a.SettingsEvery == 0 {
		a.SettingsEvery = time.Second
	}
	a.cutOffs = a.recordCutOff()
	if a.Files != nil {
		if err := a.Files.CleanUp(); err != nil {
			a.Logger.Warn("files left from an earlier run weren't removed", "err", err)
		}
	}
	backoff := time.Second
	for ctx.Err() == nil {
		s, err := config.Load(a.Paths)
		if err == nil && s.DeviceID == "" {
			err = ErrNotPaired
		}
		var key *devicekey.Key
		step := stepSettings
		if err == nil {
			step = stepKey
			key, err = devicekey.Load(a.Paths.Key)
		}
		if err != nil {
			a.Logger.Warn("not connecting", "err", err)
			a.once("connection", true, "Not connecting: "+err.Error(), notConnecting(step, err))
			if !sleep(ctx, 5*time.Second) {
				break
			}
			continue
		}
		// Longer than a removal takes is a clock that was changed, not a removal.
		if left := time.Until(s.ConnectAfter); left > 0 && left <= UnpairTime+time.Second {
			if !sleep(ctx, min(a.SettingsEvery, left)) {
				break
			}
			continue
		}
		if err := a.prepareBrowser(s); err != nil {
			a.Logger.Error("not connecting: what an earlier pairing or the browser left can't be removed", "err", err)
			a.once("connection", true, "Not connecting: "+err.Error(), "Not connecting: the browser's files can't be replaced")
			if !sleep(ctx, 5*time.Second) {
				break
			}
			continue
		}
		start := time.Now()
		err = a.session(ctx, s, key)
		if ctx.Err() != nil {
			break
		}
		if now, loadErr := config.Load(a.Paths); loadErr == nil && now.DeviceID != s.DeviceID {
			// A new pairing took this one's place (latchkey browser on). How the relay ended the old one says
			// nothing about the new one, whose key is the one on disk now.
			a.Logger.Info("paired anew; connecting again", "err", err)
			continue
		}
		wait := backoff
		var ce closeError
		switch {
		case errors.As(err, &ce) && ce.code == agentproto.CloseRevoked:
			a.Log.Event("pairing", "Removed from the account on the relay; the device key was deleted. Run latchkey install to pair again.")
			a.Logger.Warn("revoked by the relay: unpairing")
			_ = os.Remove(a.Paths.Key)
			if s2, err := config.Load(a.Paths); err == nil && s2.DeviceID == s.DeviceID {
				s2.DeviceID = ""
				_ = config.Save(a.Paths, s2)
			}
			a.Shell.StopAll("the server was removed from the account")
			a.closeBrowser()
			a.forgetLogins()
			continue
		case errors.As(err, &ce) && (ce.code == agentproto.CloseAuthFailed || ce.code == agentproto.CloseUnsupportedVersion):
			wait = 5 * time.Minute
			// Removed from the account while it was away, a machine is one the relay doesn't know. If it
			// was something else, the Mac sends the sign-ins again at the next connection.
			if ce.code == agentproto.CloseAuthFailed && ce.reason != agentproto.ReasonSuspended {
				a.closeBrowser()
				a.forgetLogins()
			}
		case errors.As(err, &ce) && ce.code == agentproto.CloseReplaced:
			wait = 30 * time.Second
		}
		if time.Since(start) > time.Minute { // it was up for a while: start the backoff again
			backoff, wait = time.Second, min(wait, time.Second)
		} else {
			backoff = nextBackoff(backoff)
		}
		a.Logger.Info("disconnected", "err", err, "retry_in", wait)
		why := describe(err)
		a.once("connection", !errors.Is(err, errReconnect),
			fmt.Sprintf("Disconnected: %v; trying again in %s", err, wait),
			fmt.Sprintf("Disconnected: %s; trying again in %s", why, wait), why)
		if !a.wait(ctx, wait, s) {
			break
		}
	}
	if errors.Is(context.Cause(ctx), ErrHandingOver) {
		return nil // the caller hands over, or closes
	}
	a.Close()
	return nil
}

// Close stops all work and saves how the tasks ended.
func (a *Agent) Close() {
	a.Shell.Close()
	a.closeBrowser()
	if a.Tasks != nil {
		a.Tasks.Settle(2 * time.Second)
	}
}

// wait is sleep that ends early when the owner pairs anew or switches the browser.
func (a *Agent) wait(ctx context.Context, d time.Duration, s config.Settings) bool {
	for end := time.Now().Add(d); time.Until(end) > 0; {
		if !sleep(ctx, min(a.SettingsEvery, time.Until(end))) {
			return false
		}
		if now, err := config.Load(a.Paths); err == nil && (now.DeviceID != s.DeviceID || now.Browser != s.Browser) {
			return true
		}
	}
	return ctx.Err() == nil
}

func (a *Agent) closeBrowser() {
	if a.Browser != nil {
		a.Browser.Close()
	}
}

// prepareBrowser runs before each connection. With the browser off, Chromium ends and the sign-ins go
// (FR-1729). The profile names the pairing it belongs to: what another one left may be another account's,
// so Chromium ends and the sign-ins and the profile go (FR-1724).
func (a *Agent) prepareBrowser(s config.Settings) error {
	owner := filepath.Join(a.Paths.Browser, "latchkey-pairing")
	was, _ := os.ReadFile(owner) //nolint:gosec // Latchkey's own file; unreadable: nobody's
	mine := string(was) == s.DeviceID
	if mine && s.Browser == config.On {
		return nil
	}
	a.closeBrowser()
	if a.Logins != nil {
		if err := a.Logins.Remove(); err != nil {
			return err
		}
	}
	if mine {
		return nil
	}
	if err := os.RemoveAll(a.Paths.Browser); err != nil || s.Browser != config.On {
		return err
	}
	if err := os.MkdirAll(a.Paths.Browser, 0o700); err != nil {
		return err
	}
	return config.WriteAtomic(owner, []byte(s.DeviceID), 0o600)
}

// once records an event unless the same public words (or key, when given) were the last thing
// recorded this way since the last connection: a reconnect loop records each reason once
// (FR-1056).
func (a *Agent) once(category string, isError bool, text, public string, key ...string) {
	k := public
	if len(key) > 0 {
		k = key[0]
	}
	if k == a.lastProblem {
		return
	}
	a.lastProblem = k
	a.Log.Private(category, isError, text, public)
}

func sleep(ctx context.Context, d time.Duration) bool {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-t.C:
		return true
	}
}

// agentURL is the relay's agent address for its https address.
func agentURL(relay string) (string, error) {
	u, err := url.Parse(strings.TrimRight(relay, "/"))
	if err != nil {
		return "", err
	}
	switch u.Scheme {
	case "https":
		u.Scheme = "wss"
	case "http":
		u.Scheme = "ws"
	default:
		return "", fmt.Errorf("the relay address must start with https://, not %q", relay)
	}
	u.Path += "/agent/v1"
	return u.String(), nil
}

// conn is one connection.
type conn struct {
	ws *websocket.Conn
	mu sync.Mutex // one writer at a time

	wrapOnce sync.Once
	wrap     chan struct{} // closed once calls that only wait should answer now

	calls       sync.Mutex
	busy        int
	unconfirmed map[string]bool // calls taken whose confirmation hasn't gone out
	leaving     chan struct{}   // made once the program is about to end; closed when no call runs
}

// wrapUp has the calls that only wait answer now, with how far their work is.
func (c *conn) wrapUp() { c.wrapOnce.Do(func() { close(c.wrap) }) }

// begin counts a call that arrived; false: the program is about to end, so the call isn't taken. The relay, which hears
// nothing of it, gives it to the next version.
func (c *conn) begin(m *agentproto.Call) bool {
	c.calls.Lock()
	defer c.calls.Unlock()
	if c.leaving != nil {
		return false
	}
	c.busy++
	if m.Tool != agentproto.TransferTool { // which is never confirmed; the relay waits for its answer all the same
		if c.unconfirmed == nil {
			c.unconfirmed = map[string]bool{}
		}
		c.unconfirmed[m.ID] = true
	}
	return true
}

func (c *conn) confirmed(id string) {
	c.calls.Lock()
	defer c.calls.Unlock()
	delete(c.unconfirmed, id)
}

// allConfirmed waits a moment for the confirmations on their way: the relay takes a call that is unconfirmed at the
// goodbye for one that never ran, and gives it to the next version.
func (c *conn) allConfirmed() bool {
	for end := time.Now().Add(2 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		c.calls.Lock()
		left := len(c.unconfirmed)
		c.calls.Unlock()
		if left == 0 || time.Now().After(end) {
			return left == 0
		}
	}
}

func (c *conn) end(id string) {
	c.confirmed(id)
	c.calls.Lock()
	defer c.calls.Unlock()
	if c.busy--; c.busy == 0 && c.leaving != nil {
		close(c.leaving)
	}
}

// leave takes no more calls, and gives what closes once those taken are answered.
func (c *conn) leave() <-chan struct{} {
	c.calls.Lock()
	defer c.calls.Unlock()
	c.leaving = make(chan struct{})
	if c.busy == 0 {
		close(c.leaving)
	}
	return c.leaving
}

func (c *conn) send(ctx context.Context, m agentproto.Message) error {
	data, err := agentproto.Encode(m)
	if err != nil {
		return err
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	return c.ws.Write(ctx, websocket.MessageText, data)
}

func (c *conn) read(ctx context.Context) (agentproto.Message, error) {
	_, data, err := c.ws.Read(ctx)
	if err != nil {
		if status := websocket.CloseStatus(err); status != -1 {
			var ce websocket.CloseError
			reason := ""
			if errors.As(err, &ce) {
				reason = ce.Reason
			}
			return nil, closeError{status, reason}
		}
		return nil, err
	}
	return agentproto.Decode(data)
}

// session is one connection from dial to its end.
func (a *Agent) session(ctx context.Context, s config.Settings, key *devicekey.Key) error {
	target, err := agentURL(s.Relay)
	if err != nil {
		return err
	}
	dialCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
	ws, _, err := websocket.Dial(dialCtx, target, &websocket.DialOptions{Subprotocols: []string{agentproto.Subprotocol}}) //nolint:bodyclose // the websocket package closes the handshake response itself
	cancel()
	if err != nil {
		return err
	}
	ws.SetReadLimit(agentproto.MaxFrameBytes)
	c := &conn{ws: ws, wrap: make(chan struct{})}
	defer func() { _ = ws.CloseNow() }()

	hsCtx, hsCancel := context.WithTimeout(ctx, 15*time.Second)
	defer hsCancel()
	msg, err := c.read(hsCtx)
	if err != nil {
		return err
	}
	challenge, ok := msg.(*agentproto.Challenge)
	if !ok {
		return fmt.Errorf("expected challenge, got %s", msg.MessageType())
	}
	sig, err := key.Sign(challenge.Nonce, s.DeviceID)
	if err != nil {
		return err
	}
	toolset := a.toolsFor(s)
	if err := c.send(hsCtx, &agentproto.Hello{
		DeviceID: s.DeviceID, Signature: sig, AppVersion: a.Version, OSVersion: osVersion(),
		Kind: agentproto.KindLinux, Name: s.MachineName(), Tools: defs(toolset), State: state(),
		Features: a.features(s),
	}); err != nil {
		return err
	}
	msg, err = c.read(hsCtx)
	if err != nil {
		return err
	}
	welcome, ok := msg.(*agentproto.Welcome)
	if !ok {
		return fmt.Errorf("expected welcome, got %s", msg.MessageType())
	}
	a.mu.Lock()
	a.settings, a.toolset, a.running = s, toolset, map[string]context.CancelFunc{}
	enableShell(a.Shell, s)
	a.mu.Unlock()
	name := s.MachineName()
	if welcome.Name != "" {
		name = welcome.Name
	}
	a.Logger.Info("connected", "relay", s.Relay, "name", name)
	a.Log.Private("connection", false, fmt.Sprintf("Connected to %s as %q", s.Relay, name), fmt.Sprintf("Connected as %q", name))
	a.lastProblem = ""
	if a.OnWelcome != nil {
		a.OnWelcome()
	}

	// Not ended by ctx: before an update the running calls still finish.
	sessCtx, stop := context.WithCancel(context.WithoutCancel(ctx))
	defer stop()
	a.tellFinished(sessCtx, c, welcome)
	defer a.Shell.OnLong(nil)
	errs := make(chan error, 3)
	audits := make(chan *agentproto.Audit, 4)
	saved := make(chan *agentproto.AuditCheckpointSaved, 4)
	read := make(chan struct{})
	go func() {
		defer close(read)
		errs <- a.readLoop(sessCtx, c, audits, saved)
	}()
	go func() { errs <- a.heartbeat(sessCtx, c, time.Duration(welcome.HeartbeatIntervalS)*time.Second) }()
	go func() { errs <- a.watchSettings(sessCtx, c) }()
	go a.auditCheck(sessCtx, c, audits, saved)

	select {
	case err = <-errs:
	case <-ctx.Done():
		reason := agentproto.ReasonUserQuit
		var answered <-chan struct{}
		most := finishInStop
		switch {
		case a.Stopping != nil && a.Stopping():
			reason = agentproto.ReasonSystemShutdown
		case errors.Is(context.Cause(ctx), ErrHandingOver):
			reason, answered, most = agentproto.ReasonUpdating, c.leave(), finishMost
			c.wrapUp()
		case errors.Is(context.Cause(ctx), ErrUpdating):
			reason, answered, most = agentproto.ReasonUpdating, c.leave(), finishMost
		case a.Updating != nil && a.Updating():
			reason, answered = agentproto.ReasonUpdating, c.leave()
		}
		if answered == nil || c.allConfirmed() {
			_ = c.send(context.Background(), &agentproto.Goodbye{Reason: reason, State: state()})
		}
		if answered != nil {
			a.finishCalls(answered, errs, most)
		}
		_ = ws.Close(websocket.StatusNormalClosure, "")
		err = ctx.Err()
	}
	a.cancelAll()
	stop()
	<-read // sign-ins that just came are kept by now, so what follows can remove them
	return err
}

// finishCalls waits until the calls taken are answered.
func (a *Agent) finishCalls(answered <-chan struct{}, errs <-chan error, most time.Duration) {
	start := time.Now()
	select {
	case <-answered:
		a.Logger.Info("ending for an update: every call is answered", "after", time.Since(start).Round(time.Millisecond))
	case err := <-errs:
		a.Logger.Warn("ending for an update: the connection ended before every call was answered", "err", err)
	case <-time.After(most):
		a.Logger.Warn("ending for an update: calls that still run are cut off", "after", most)
	}
}

// features names the parts of the protocol this machine takes part in. Only one that offers the
// browser is sent the owner's sign-ins.
func (a *Agent) features(s config.Settings) []string {
	out := []string{
		agentproto.FeatureAudit, agentproto.FeatureAuditCheckpoint, agentproto.FeatureReportPart, agentproto.FeatureReceived,
		agentproto.FeatureWrapUp,
	}
	if a.Tasks != nil {
		out = append(out, agentproto.FeatureTasks)
	}
	if s.Browser == config.On && a.Browser != nil && a.Logins != nil {
		out = append(out, agentproto.FeatureLogins)
	}
	return out
}

// forgetLogins deletes the owner's sign-ins: this machine is no longer on their account.
func (a *Agent) forgetLogins() {
	if a.Logins == nil {
		return
	}
	if err := a.Logins.Remove(); err != nil {
		a.Logger.Error("sign-ins not removed", "err", err)
	}
}

// takeLogins keeps the sign-ins the owner's Mac sent. The log says how many, never which.
func (a *Agent) takeLogins(m *agentproto.Logins) {
	kept, err := a.Logins.Replace(m)
	switch {
	case err != nil:
		a.Logger.Error("sign-ins not saved", "err", err)
		a.Log.Private("logins", true, "The sign-ins from the Mac couldn't be saved: "+err.Error(), "The sign-ins from the Mac couldn't be saved")
	case !kept:
		a.Logger.Info("sign-ins from the Mac are the ones held, or older", "count", len(m.Logins))
	default:
		a.Logger.Info("sign-ins saved", "count", len(m.Logins))
		a.Log.Event("logins", "Took %d sign-ins from the Mac, in place of those held", len(m.Logins))
	}
}

// toolsFor is the toolset the settings turn on; paused changes nothing here (calls are answered
// "paused" instead, as the Mac's Pause).
func (a *Agent) toolsFor(s config.Settings) map[string]tools.Tool {
	out := map[string]tools.Tool{}
	var list []tools.Tool
	if s.Shell == config.On {
		list = append(list, a.Shell.Tools()...)
	}
	list = append(list, a.Files.Tools(s.Files)...)
	if s.Browser == config.On && a.Browser != nil {
		a.Browser.Allow(s.Files)
		list = append(list, a.Browser.Tools()...)
	}
	list = append(list, latchkeylog.Tool(a.Log, a.Log.Files(), a.Version)) // always (FR-1052)
	for _, t := range list {
		out[t.Def.Name] = t
	}
	return out
}

func defs(toolset map[string]tools.Tool) []*mcp.Tool {
	out := make([]*mcp.Tool, 0, len(toolset))
	for _, name := range sortedKeys(toolset) {
		out = append(out, toolset[name].Def)
	}
	return out
}

func sortedKeys(m map[string]tools.Tool) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	for i := range keys { // tiny lists: insertion sort keeps this dependency-free
		for j := i; j > 0 && keys[j] < keys[j-1]; j-- {
			keys[j], keys[j-1] = keys[j-1], keys[j]
		}
	}
	return keys
}

func (a *Agent) readLoop(ctx context.Context, c *conn, audits chan<- *agentproto.Audit,
	saved chan<- *agentproto.AuditCheckpointSaved,
) error {
	for {
		msg, err := c.read(ctx)
		if err != nil {
			return err
		}
		switch m := msg.(type) {
		case *agentproto.Call:
			if !c.begin(m) {
				a.Logger.Info("a call came as the program ends for an update; the next version gets it", "call", m.ID)
				continue
			}
			go func() {
				defer c.end(m.ID)
				a.call(ctx, c, m)
			}()
		case *agentproto.WrapUp:
			a.Logger.Info("the relay is about to restart: waiting calls answer now")
			c.wrapUp()
		case *agentproto.Cancel:
			a.mu.Lock()
			cancel := a.running[m.ID]
			a.mu.Unlock()
			if cancel != nil {
				cancel()
			}
		case *agentproto.Audit:
			select {
			case audits <- m:
			default:
			}
		case *agentproto.AuditCheckpointSaved:
			select {
			case saved <- m:
			default:
			}
		case *agentproto.Logins:
			if a.Logins == nil {
				return errors.New("sign-ins sent to a machine that keeps none")
			}
			a.takeLogins(m)
		case *agentproto.Notice, *agentproto.Clients:
			// A server shows no notices and lists no apps; the relay doesn't send them to it.
		default:
			return fmt.Errorf("unexpected %s from the relay", msg.MessageType())
		}
	}
}

// call runs one tool call and answers it.
func (a *Agent) call(ctx context.Context, c *conn, m *agentproto.Call) {
	if m.Tool == agentproto.TransferTool {
		a.transfer(ctx, c, m)
		return
	}
	if m.Tool == agentproto.ReportPartTool {
		// The relay asks for this server's part of a problem report (spec 014 FR-1445): not one
		// of Claude's calls, so it is logged as an event, not as a call. Not while the owner paused
		// Claude's access (security review 2026-11-25).
		a.mu.Lock()
		paused := a.settings.Paused
		a.mu.Unlock()
		res := tools.Failf("The server's owner paused the AI's access, so it gives no part of a problem report now.")
		if !paused {
			res = a.reportPart(m.Arguments)
		}
		sent := res.Encode(m.ID)
		if err := c.send(ctx, sent); err != nil {
			a.Logger.Warn("report part not sent", "call", m.ID, "err", err)
		}
		a.Log.Event("app", "Sent this server's part of a problem report to the relay")
		return
	}
	if m.Tool == agentproto.TaskGetTool || m.Tool == agentproto.TaskCancelTool {
		sent := a.task(m).Encode(m.ID)
		if err := c.send(ctx, sent); err != nil {
			a.Logger.Warn("a task's state not sent", "call", m.ID, "err", err)
		}
		return
	}
	start := time.Now()
	deadline := time.Duration(m.DeadlineMS) * time.Millisecond
	if deadline <= 0 {
		deadline = agentproto.DefaultDeadline
	}
	callCtx, cancel := context.WithTimeout(ctx, deadline)
	defer cancel()
	a.mu.Lock()
	a.running[m.ID] = cancel
	a.mu.Unlock()
	defer func() {
		a.mu.Lock()
		delete(a.running, m.ID)
		a.mu.Unlock()
	}()
	a.mark(m, start)
	// The relay learns that this server has the call before anything runs (FR-022e), so a call
	// that kills this program is in its audit too. When it can't be sent the connection is ending.
	unconfirmed := c.send(ctx, &agentproto.Received{ID: m.ID})
	c.confirmed(m.ID)
	// Read only now: sending can wait, and a pause or a cancel meanwhile holds.
	a.mu.Lock()
	s := a.settings
	tool, ok := a.toolset[m.Tool]
	a.mu.Unlock()

	var res tools.Result
	switch {
	case unconfirmed != nil:
		res = tools.Failf("The connection to the relay ended as this call arrived. Nothing was done.")
	case callCtx.Err() != nil:
		res = tools.Failf("The call was cancelled or ran out of time before it started. Nothing was done.")
	case s.Paused:
		res = tools.Failf("The server's owner paused the AI's access to this server (latchkey resume turns it back on).")
	case !ok:
		res = tools.Failf("%s isn't turned on on this server.", m.Tool)
	default:
		res = run(tools.WithWrapUp(tools.WithPut(callCtx, m.Put), c.wrap), tool, m.Arguments)
	}
	if m.Task && res.Goes != nil && a.Tasks != nil {
		task, err := a.Tasks.Begin(s.DeviceID, m.Tool, start, res.Goes)
		if err != nil { // the plain answer says how to go on
			a.Logger.Error("a task couldn't be kept", "call", m.ID, "err", err)
		} else {
			res.Task = task
			if res.Goes.Untold != nil {
				res.Goes.Untold()
			}
			a.Log.Event("task", "Call %s goes on as task %s", m.ID, task.ID)
		}
	}
	// Shell's answers name the running and kept commands (FR-1032). The other tools' don't: a server's commands can be many, and other chats'.
	if footer := a.Shell.Footer(); footer != "" && strings.HasPrefix(m.Tool, "shell_") {
		res.Content = append(res.Content, tools.Content{"type": "text", "text": "\n" + footer})
	}
	sent := res.Encode(m.ID)
	if err := c.send(ctx, sent); err != nil {
		a.Logger.Warn("result not sent", "call", m.ID, "err", err)
		a.Log.Private("connection", true, fmt.Sprintf("The answer to call %s couldn't be sent: %v", m.ID, err),
			"An answer couldn't be sent to the relay: "+describe(err))
	}
	// A call never fails for its log; one that couldn't be logged keeps its mark for the next start.
	if a.Log.Add(callEntry(m, sent, time.Since(start))) == nil {
		a.unmark(m.ID)
	}
}

// task answers what an app asks about a task, or has it stopped. The app asks every few seconds, so these are no calls in the
// log; the task's beginning and end are events there.
func (a *Agent) task(m *agentproto.Call) tools.Result {
	a.mu.Lock()
	s := a.settings
	a.mu.Unlock()
	var args agentproto.TaskArgs
	if err := json.Unmarshal(m.Arguments, &args); err != nil || a.Tasks == nil {
		return tools.Failf("No such task.")
	}
	if m.Tool == agentproto.TaskCancelTool { // also while paused: it only ends something
		return a.Tasks.Cancel(s.DeviceID, args.Task)
	}
	res := a.Tasks.Get(s.DeviceID, args.Task)
	if s.Paused && res.Task != nil { // the result waits until the owner lets the AI in again
		res = tools.Result{Content: []tools.Content{}, Task: res.Task}
		res.Task.Status, res.Task.KeptUntil = agentproto.TaskWorking, time.Time{}
		res.Task.Message = "The server's owner paused the AI's access to this server."
	}
	return res
}

// callEntry is a call's line in the activity log (FR-1057): the arguments as they came and the
// content exactly as sent to the relay, images included, nothing cut.
func callEntry(m *agentproto.Call, sent *agentproto.Result, took time.Duration) activity.Entry {
	return activity.Entry{
		Kind: "call", CallID: m.ID, Tool: m.Tool, Client: m.Client, Origin: m.Origin, Arguments: m.Arguments,
		Result: sent.Content, IsError: sent.IsError, DurationMS: took.Milliseconds(),
	}
}

// run runs a tool, turning a panic into an error answer (security review, 2026-10-31).
func run(ctx context.Context, t tools.Tool, raw json.RawMessage) (res tools.Result) {
	defer func() {
		if p := recover(); p != nil {
			res = tools.Failf("%s failed unexpectedly: %v", t.Def.Name, p)
		}
	}()
	args, err := tools.ParseArgs(raw)
	if err != nil {
		return tools.Failf("%v", err)
	}
	return t.Run(ctx, args)
}

func (a *Agent) cancelAll() {
	a.mu.Lock()
	defer a.mu.Unlock()
	for _, cancel := range a.running {
		cancel()
	}
}

func (a *Agent) heartbeat(ctx context.Context, c *conn, every time.Duration) error {
	if every <= 0 {
		every = 15 * time.Second
	}
	t := time.NewTicker(every)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-t.C:
			if err := c.send(ctx, &agentproto.StateUpdate{State: state()}); err != nil {
				return err
			}
		}
	}
}

// tellFinished has the relay told of long commands that end while this connection lasts, when it asked for
// that: one that doesn't know the message would close the connection over it (FR-1037).
func (a *Agent) tellFinished(ctx context.Context, c *conn, welcome *agentproto.Welcome) {
	if !welcome.TellsFinished {
		return
	}
	a.Shell.OnLong(func(m *agentproto.CommandFinished) {
		if err := c.send(ctx, m); err != nil {
			a.Logger.Warn("couldn't tell the relay that a long command ended", "err", err)
			return
		}
		a.Logger.Info("told the relay that a long command ended", "seconds", m.Seconds)
	})
}

// enableShell sets Shell's own switch from the settings.
func enableShell(sh *shell.Shell, s config.Settings) {
	sh.SetEnabled(s.Shell == config.On && !s.Paused, shellOffReason(s))
}

func shellOffReason(s config.Settings) string {
	if s.Paused {
		return "the server's owner paused the AI's access"
	}
	return "the server's owner turned Shell off"
}

// errReconnect ends a session so the next hello carries a new name, pairing or browser.
var errReconnect = errors.New("the settings changed: reconnecting")

// watchSettings follows settings.json: new levels change the tool list at once, Shell off or
// pause stops running commands (FR-310's rule), a new name reconnects, and so does the browser turned on
// or off: only a hello asks the relay for the sign-ins (FR-1729).
func (a *Agent) watchSettings(ctx context.Context, c *conn) error {
	t := time.NewTicker(a.SettingsEvery)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-t.C:
		}
		s, err := config.Load(a.Paths)
		if err != nil {
			continue // a half-written or broken file: keep the settings in force
		}
		a.mu.Lock()
		old := a.settings
		a.mu.Unlock()
		if reflect.DeepEqual(s, old) {
			continue
		}
		if s.DeviceID != old.DeviceID || s.Relay != old.Relay || s.MachineName() != old.MachineName() || s.Browser != old.Browser {
			if s.Browser != old.Browser {
				a.Log.Event("settings", "Tools changed: browser %s", s.Browser)
			}
			return errReconnect
		}
		if s.Paused != old.Paused {
			if s.Paused {
				a.Log.Event("pause", "The server's owner paused the AI's access")
			} else {
				a.Log.Event("pause", "The server's owner resumed the AI's access")
			}
		}
		enableShell(a.Shell, s) // first refuse new commands, then stop the running ones
		if (old.Shell == config.On && s.Shell != config.On) || (!old.Paused && s.Paused) {
			a.Shell.StopAll(shellOffReason(s))
		}
		toolset := a.toolsFor(s)
		a.mu.Lock()
		changed := !reflect.DeepEqual(defs(toolset), defs(a.toolset))
		a.settings, a.toolset = s, toolset
		a.mu.Unlock()
		a.stopTransfers(s)
		if s.Paused && !old.Paused && a.Browser != nil {
			a.Browser.StopSaves()
		}
		if changed {
			a.Log.Event("settings", "Tools changed: shell %s, files %s", s.Shell, s.Files)
			if err := c.send(ctx, &agentproto.ToolsUpdate{Tools: defs(toolset)}); err != nil {
				return err
			}
		}
	}
}
