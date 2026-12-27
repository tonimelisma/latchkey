package agent

import (
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"path/filepath"
	"strings"
	"time"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// transfer moves a file's bytes for the relay. It isn't one of Claude's calls (files_get and
// files_put are), so it leaves no mark and is logged as an event, without its arguments: they hold
// the one-time token.
func (a *Agent) transfer(ctx context.Context, c *conn, m *agentproto.Call) {
	start := time.Now()
	deadline := time.Duration(m.DeadlineMS) * time.Millisecond
	if deadline <= 0 || deadline > agentproto.MaxTransferTime {
		deadline = agentproto.MaxTransferTime
	}
	ctx, cancel := context.WithTimeout(ctx, deadline)
	defer cancel()
	var args agentproto.TransferArgs
	bad := json.Unmarshal(m.Arguments, &args)
	a.mu.Lock()
	a.running[m.ID] = cancel
	if a.moving == nil {
		a.moving = map[string]moving{}
	}
	a.moving[m.ID] = moving{cancel, args.Direction}
	a.mu.Unlock()
	defer func() {
		a.mu.Lock()
		delete(a.running, m.ID)
		delete(a.moving, m.ID)
		a.mu.Unlock()
	}()
	if err := c.send(ctx, &agentproto.Received{ID: m.ID}); err != nil {
		return // the connection is ending, and the relay's request with it
	}
	// Read after the transfer is listed as running: a pause or a lower level that comes later
	// finds it there and ends it.
	a.mu.Lock()
	s := a.settings
	a.mu.Unlock()
	relay, badRelay := url.Parse(s.Relay)

	var res tools.Result
	what := "A file transfer"
	switch {
	case bad != nil || badRelay != nil:
		res = tools.Failf("The transfer's arguments can't be read.")
	case s.Paused:
		res = tools.Failf("The server's owner paused the AI's access to this server.")
	default:
		res, what = a.move(ctx, s.Files, relay, args)
	}
	if err := c.send(context.WithoutCancel(ctx), res.Encode(m.ID)); err != nil {
		a.Logger.Warn("a transfer's outcome wasn't sent", "err", err)
	}
	said := fmt.Sprintf("%s in %.1f s", what, time.Since(start).Seconds())
	if res.IsError {
		why := fmt.Sprint(res.Content[0]["text"])
		if args.Path != "" { // the log has the file's name, never its folder
			why = strings.ReplaceAll(why, args.Path, filepath.Base(args.Path))
		}
		said = fmt.Sprintf("%s failed after %.1f s: %s", what, time.Since(start).Seconds(), why)
	}
	a.Log.Private("files", res.IsError, said, "A file transfer")
}

// move runs the transfer and names it for the log.
func (a *Agent) move(ctx context.Context, level string, relay *url.URL, args agentproto.TransferArgs) (tools.Result, string) {
	res, m := a.Files.Transfer(ctx, level, relay, args)
	if m.Sent {
		return res, fmt.Sprintf("Sending %s (%d bytes from byte %d)", filepath.Base(m.Path), m.Size, args.Offset)
	}
	return res, fmt.Sprintf("Taking a file of %d bytes", m.Size)
}

type moving struct {
	cancel    context.CancelFunc
	direction string
}

// stopTransfers ends the transfers the settings no longer allow.
func (a *Agent) stopTransfers(s config.Settings) {
	a.mu.Lock()
	defer a.mu.Unlock()
	for _, t := range a.moving {
		allowed := !s.Paused && (s.Files == config.FilesWrite || (s.Files == config.FilesRead && t.direction == agentproto.TransferSend))
		if !allowed {
			t.cancel()
		}
	}
}
