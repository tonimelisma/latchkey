package hub

import (
	"context"
	"sync"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/store"
)

// The Mac's sign-ins on their way to browser containers (docs/design/linux-browser.md): the relay
// asks a Mac for them when a container of the same account is online, and passes them on. They are
// never stored or logged; the log says only that a list went by, and how many.

// takesLogins: a machine the owner approved as a browser container when it was paired, the only kind that
// gets sign-ins. Its own word for it (the feature) isn't enough: any server someone got into could
// say so.
func (c *conn) takesLogins() bool { return c.loginsFeature && c.device.TakesLogins }

// givesLogins: a Mac that sends them.
func (c *conn) givesLogins() bool { return c.loginsFeature && c.device.Kind == store.KindMac }

// others are the online connections of the same account that want is true for.
func (c *conn) others(ctx context.Context, want func(*conn) bool) []*conn {
	devices, err := c.hub.store.ActiveDevices(ctx, c.device.UserID)
	if err != nil {
		c.hub.cfg.Logger.Error("list machines for sign-ins", "device", c.device.ID, "err", err)
		return nil
	}
	var out []*conn
	for _, d := range devices {
		if o := c.hub.conn(d.ID); o != nil && o != c && want(o) {
			out = append(out, o)
		}
	}
	return out
}

// wantLogins runs once a connection is registered: whichever of a Mac and a container comes second
// finds the other, so the Mac is asked in every order.
func (c *conn) wantLogins(ctx context.Context) {
	ctx = context.WithoutCancel(ctx)
	var ask []*conn
	switch {
	case c.takesLogins():
		ask = c.others(ctx, (*conn).givesLogins)
	case c.givesLogins() && len(c.others(ctx, (*conn).takesLogins)) > 0:
		ask = []*conn{c}
	}
	for _, mac := range ask {
		go mac.sendLogins(ctx, &agentproto.LoginsWanted{}, 0)
	}
}

// passLogins gives a Mac's list to every container of its account that is online; one that isn't
// asks again when it connects.
func (c *conn) passLogins(ctx context.Context, m *agentproto.Logins) {
	ctx = context.WithoutCancel(ctx)
	for _, o := range c.others(ctx, (*conn).takesLogins) {
		if o.logins.put(m) {
			go o.logins.empty(func(m *agentproto.Logins) { o.sendLogins(ctx, m, len(m.Logins)) })
		}
	}
}

// outbox holds the one list still to be sent to a container: a newer one takes its place, so a list
// never overtakes the one after it.
type outbox struct {
	mu      sync.Mutex
	next    *agentproto.Logins
	sending bool
}

// put leaves a list to be sent, and reports whether nobody is sending yet.
func (o *outbox) put(m *agentproto.Logins) bool {
	o.mu.Lock()
	defer o.mu.Unlock()
	o.next = m
	start := !o.sending
	o.sending = true
	return start
}

func (o *outbox) empty(send func(*agentproto.Logins)) {
	for {
		o.mu.Lock()
		m := o.next
		o.next = nil
		if m == nil {
			o.sending = false
			o.mu.Unlock()
			return
		}
		o.mu.Unlock()
		send(m)
	}
}

// sendLogins writes on a goroutine of its own: a slow machine holds up neither the other's calls nor
// its start. A list written anew can be longer than the one that came; one too long for the container
// would end its connection each time, so it isn't sent.
func (c *conn) sendLogins(ctx context.Context, m agentproto.Message, count int) {
	if data, err := agentproto.Encode(m); err != nil || len(data) > agentproto.MaxFrameBytes {
		c.hub.cfg.Logger.Error("sign-ins too long to send", "device", c.device.ID, "count", count, "err", err)
		return
	}
	if err := c.send(ctx, m); err != nil {
		c.hub.cfg.Logger.Warn("sign-ins message not sent", "type", m.MessageType(), "device", c.device.ID, "err", err)
		return
	}
	c.hub.cfg.Logger.Info("sign-ins message sent", "type", m.MessageType(), "device", c.device.ID, "count", count)
}
