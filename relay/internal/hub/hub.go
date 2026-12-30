// Package hub holds the live connections from Macs. It authenticates them, keeps
// their latest state in the store, forwards tool calls with deadlines, and never queues a call
// for later (FR-025).
package hub

import (
	"bytes"
	"cmp"
	"context"
	"crypto/ecdsa"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"hash/maphash"
	"io"
	"log/slog"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/coder/websocket"
	"github.com/modelcontextprotocol/go-sdk/mcp"
	"golang.org/x/time/rate"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/events"
	"github.com/tonimelisma/latchkey/relay/internal/limit"
	"github.com/tonimelisma/latchkey/relay/internal/store"
)

// Call failures. All of them are answered to Claude as normal tool results.
var (
	ErrOffline      = errors.New("mac offline")
	ErrTimeout      = errors.New("mac did not answer before the deadline")
	ErrRevoked      = errors.New("mac revoked during the call")
	ErrDisconnected = errors.New("mac disconnected during the call")
)

// writeTimeout bounds every frame the relay writes, so a stuck socket never blocks a caller.
const writeTimeout = 5 * time.Second

// Config tunes the hub. Zero values take the contract's defaults.
type Config struct {
	HandshakeTimeout  time.Duration // hello must arrive within this; default 10 s
	HeartbeatInterval time.Duration // told to the agent in welcome; default 15 s
	OfflineAfter      time.Duration // silence that means offline; default 2 × heartbeat + 5 s
	PingInterval      time.Duration // WebSocket pings; default 15 s
	// For RejoinWindow after the relay starts, a call to a machine that is about to reconnect (see
	// Rejoining) waits up to RejoinWait for it (FR-014b). Zero, either one: no wait.
	RejoinWindow time.Duration
	RejoinWait   time.Duration
	// UpdateWait is how long a call waits for a machine that restarts for its own update, the time it still takes to
	// answer the calls it has included (FR-014d); default 40 s.
	UpdateWait time.Duration
	// A connection may send FrameBurst frames at once, then one every FrameInterval; more closes
	// it with 4005 (FR-091). Defaults 60 and 200 ms: the app sends state every 15 s and on change.
	FrameBurst    int
	FrameInterval time.Duration
	Now           func() time.Time
	Logger        *slog.Logger
	// Events records connections, their ends, keep-awake changes, refused handshakes, and an
	// unpairing from the Mac (FR-631). Nil records nothing.
	Events *events.Recorder

	// OnToolsChanged is called when a user's Mac tool list may have changed.
	OnToolsChanged func(userID string)
	// OnSharingChanged is called when a machine's choice to share problem reports changed
	// (spec 014 FR-1401, FR-1403).
	OnSharingChanged func(userID string)
	// ReportsBlocked is told to every machine in its welcome (spec 014 FR-1415a).
	ReportsBlocked bool
	// NoticesOnConnect returns notices to send right after welcome. previous is the device's
	// previous connection time (zero if none).
	NoticesOnConnect func(ctx context.Context, d store.Device, previous time.Time) []*agentproto.Notice
	// Clients returns the user's apps with access, newest approval first (FR-190). Nil: the
	// relay never sends a clients message.
	Clients func(ctx context.Context, userID string) ([]agentproto.Client, error)
	// RevokeClient removes one app's access if it belongs to the user, and reports whether it
	// removed anything (FR-191).
	RevokeClient func(ctx context.Context, userID, id string) bool
	// CommandFinished tells the owner's Macs that a long command on the server d ended.
	CommandFinished func(ctx context.Context, d store.Device, m *agentproto.CommandFinished)
}

// Hub is an http.Handler for /agent/v1.
type Hub struct {
	store   *store.Store
	cfg     Config
	started time.Time

	mu     sync.Mutex
	conns  map[string]*conn // device ID → live connection
	closed bool
	told   *limit.Keyed // by device ID: long commands its owner is told of (FR-1037)
	// running counts the agent connections being served, from accept until their last event is
	// recorded, so Close returns only after nothing of theirs can still be written. Added to
	// only under mu while not closed.
	running sync.WaitGroup

	// persistLocks order the store writes of one device's connections without holding mu (which
	// every Online and Call takes) across a database write. A fixed set shared by all devices.
	persistLocks [64]sync.Mutex

	// beforeRegister, if set by a test, runs between a connection's authentication and its
	// registration.
	beforeRegister func()
}

func (h *Hub) persistLock(deviceID string) *sync.Mutex {
	return &h.persistLocks[maphash.String(persistSeed, deviceID)%uint64(len(h.persistLocks))]
}

var persistSeed = maphash.MakeSeed()

// New creates a hub. Devices still marked online from before a restart are marked offline.
func New(st *store.Store, cfg Config) *Hub {
	if cfg.HandshakeTimeout == 0 {
		cfg.HandshakeTimeout = 10 * time.Second
	}
	if cfg.HeartbeatInterval == 0 {
		cfg.HeartbeatInterval = 15 * time.Second
	}
	if cfg.OfflineAfter == 0 {
		cfg.OfflineAfter = 2*cfg.HeartbeatInterval + 5*time.Second
	}
	if cfg.PingInterval == 0 {
		cfg.PingInterval = 15 * time.Second
	}
	if cfg.FrameBurst == 0 {
		cfg.FrameBurst = 60
	}
	if cfg.FrameInterval == 0 {
		cfg.FrameInterval = 200 * time.Millisecond
	}
	if cfg.UpdateWait == 0 {
		cfg.UpdateWait = 40 * time.Second
	}
	if cfg.Now == nil {
		cfg.Now = time.Now
	}
	if cfg.Logger == nil {
		cfg.Logger = slog.Default()
	}
	if cfg.OnSharingChanged == nil {
		cfg.OnSharingChanged = func(string) {}
	}
	if cfg.OnToolsChanged == nil {
		cfg.OnToolsChanged = func(string) {}
	}
	h := &Hub{store: st, cfg: cfg, started: cfg.Now(), conns: map[string]*conn{}, told: limit.NewKeyed(10, time.Minute)}
	if err := st.MarkAllOffline(context.Background()); err != nil {
		cfg.Logger.Error("mark devices offline", "err", err)
	}
	// No call survives a restart either: the rows of calls the last run left running are closed
	// and chained now (FR-022c), so each machine's chain holds them before any new call.
	if n, err := st.CloseUnfinishedAudits(context.Background()); err != nil {
		cfg.Logger.Error("close unfinished audit rows", "err", err)
	} else if n > 0 {
		cfg.Logger.Warn("closed audit rows of calls the last run left running", "closed", n)
	}
	return h
}

func (h *Hub) now() time.Time { return h.cfg.Now().UTC() }

// Connected is how many machines have a live connection (the hourly stats line, FR-218).
func (h *Hub) Connected() int {
	h.mu.Lock()
	defer h.mu.Unlock()
	return len(h.conns)
}

// Online reports whether the device has a live connection.
func (h *Hub) Online(deviceID string) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	_, ok := h.conns[deviceID]
	return ok
}

// rejoinSeen is how shortly before the relay's start a machine must have been connected for it to
// be expected back: longer than a slow restart (over a minute).
const rejoinSeen = 5 * time.Minute

// updateWindow is how long after a machine's goodbye for its own update it is expected back: longer than a slow
// install, shorter than what would make every call to a machine that never came back wait.
const updateWindow = 2 * time.Minute

// Rejoining says whether a machine that isn't connected is about to be: it said that it restarts for an update
// (FR-014d), or the relay started within RejoinWindow, and the machine was connected shortly before that and
// didn't say goodbye (FR-014b).
func (h *Hub) Rejoining(st store.DeviceState) bool {
	if st.OfflineReason == agentproto.ReasonUpdating {
		return h.cfg.Now().Sub(st.LastSeenAt) < updateWindow
	}
	return h.cfg.RejoinWait > 0 && h.cfg.Now().Sub(h.started) < h.cfg.RejoinWindow &&
		st.OfflineReason == "" && !st.LastSeenAt.IsZero() && h.started.Sub(st.LastSeenAt) < rejoinSeen
}

// rejoined is the device's connection once it has one that takes calls, waiting for a machine that is Rejoining
// or about to restart for its update; nil when it has none.
func (h *Hub) rejoined(ctx context.Context, deviceID string) *conn {
	if c := h.staying(deviceID); c != nil {
		return c
	}
	most := h.cfg.UpdateWait
	if h.conn(deviceID) == nil {
		st, err := h.store.DeviceState(ctx, deviceID)
		if err != nil || !h.Rejoining(st) {
			return h.staying(deviceID)
		}
		if st.OfflineReason != agentproto.ReasonUpdating {
			most = h.cfg.RejoinWait
		}
	}
	begin := time.Now()
	wait, cancel := context.WithTimeout(ctx, most)
	defer cancel()
	look := time.NewTicker(100 * time.Millisecond)
	defer look.Stop()
	for {
		c := h.staying(deviceID)
		if c != nil || wait.Err() != nil {
			h.cfg.Logger.Info("a call waited for its machine to be back",
				"device", deviceID, "waited_ms", time.Since(begin).Milliseconds(), "connected", c != nil)
			return c
		}
		select {
		case <-wait.Done():
		case <-look.C:
		}
	}
}

// staying is the device's connection, unless the machine said on it that it restarts for an update.
func (h *Hub) staying(deviceID string) *conn {
	c := h.conn(deviceID)
	if c == nil {
		return nil
	}
	select {
	case <-c.leaving:
		return nil
	default:
		return c
	}
}

// AnswersReportPart says whether the machine is online and announced that it answers the
// relay's request for its part of a problem report (spec 014 FR-1443).
func (h *Hub) AnswersReportPart(deviceID string) bool {
	c := h.conn(deviceID)
	return c != nil && c.reportPart
}

// KnowsTasks says whether the machine is online and announced that it answers for tasks (FR-1070).
func (h *Hub) KnowsTasks(deviceID string) bool {
	c := h.conn(deviceID)
	return c != nil && c.tasks
}

func (h *Hub) conn(deviceID string) *conn {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.conns[deviceID]
}

// Call forwards a tool call to the device with a new call id and waits for its result, at most
// until deadline. progress, if not nil, receives progress messages.
func (h *Hub) Call(ctx context.Context, deviceID, tool string, args json.RawMessage, deadline time.Duration,
	progress func(*agentproto.Progress),
) (*agentproto.Result, error) {
	res, _, err := h.CallWithID(ctx, deviceID, agentproto.NewCallID(), tool, args, deadline, CallOptions{Progress: progress})
	return res, err
}

// CallOptions are the optional parts of a call.
type CallOptions struct {
	// Client is the name of the Claude app that made the call, as the audit records it (FR-637;
	// "" when unknown).
	Client string
	// Origin is what else is known of where the call came from (FR-637b); nil when nothing.
	Origin *agentproto.Origin
	// Put is the relay's part of a files_put call; nil for every other call.
	Put *agentproto.Put
	// Task says that the app takes a task instead of the result; only a machine that knows tasks is told.
	Task bool
	// Progress, if not nil, receives progress messages.
	Progress func(*agentproto.Progress)
	// Received, if not nil, is called at most once, before CallWithID returns and on its
	// goroutine, when the machine is known to have the call (FR-022d): it said so. One that
	// doesn't announce agentproto.FeatureReceived is taken to have it once it is sent. An answer
	// says it too, so a call that returns a result may not have called this.
	Received func()
	// Late, if not nil, receives the machine's answer when it comes after the deadline, within
	// LateKeep (FR-1458), on a goroutine of its own.
	Late func(LateAnswer)
}

// Delivery is how a machine's answer arrived (FR-1459): the size of its frame, and how long the
// frame took from its first bytes to its last at the relay, so a slow link shows as one (an
// image read can take milliseconds on a Mac and seconds to reach the relay).
type Delivery struct {
	Bytes      int
	TransferMS int64
}

// LateAnswer is a machine's answer that came after the relay stopped waiting (FR-1458).
type LateAnswer struct {
	Result   *agentproto.Result
	Delivery Delivery
	// Late is how long after the deadline it came.
	Late time.Duration
}

// LateKeep is how long after its deadline a call's answer is still taken as a late answer;
// later ones are ignored, as unknown ones are.
const LateKeep = 10 * time.Minute

// maxLate bounds how many timed-out calls one connection remembers.
const maxLate = 256

// CallWithID is Call with the call's id made by the caller (agentproto.NewCallID), which also
// stores it in the audit (FR-632), and the call's options; it also says how the answer arrived.
func (h *Hub) CallWithID(ctx context.Context, deviceID, callID, tool string, args json.RawMessage,
	deadline time.Duration, o CallOptions,
) (*agentproto.Result, Delivery, error) {
	for {
		c := h.rejoined(ctx, deviceID)
		if c == nil {
			return nil, Delivery{}, ErrOffline
		}
		// One that met the machine's goodbye for its update never ran: the machine's next connection gets it.
		res, d, err := c.call(ctx, callID, tool, args, deadline, o)
		if !errors.Is(err, errLeaving) {
			return res, d, err
		}
	}
}

// Revoke closes the device's connection with 4002; in-flight calls fail with ErrRevoked.
// The caller has already revoked the device in the store.
func (h *Hub) Revoke(deviceID string) {
	if c := h.conn(deviceID); c != nil {
		c.closeWith(ErrRevoked, agentproto.CloseRevoked, "device revoked")
	}
}

// SendNotice delivers a notice to an online device.
func (h *Hub) SendNotice(ctx context.Context, deviceID string, n *agentproto.Notice) error {
	c := h.conn(deviceID)
	if c == nil {
		return ErrOffline
	}
	return c.send(ctx, n)
}

// WrapUp asks every machine that knows how to answer the calls that only wait for long work now (FR-014c): such a wait
// can last minutes, and a restart gives the calls seconds.
func (h *Hub) WrapUp(ctx context.Context) {
	h.mu.Lock()
	var busy []*conn
	for _, c := range h.conns {
		c.mu.Lock()
		if c.wrapUp && len(c.pending) > 0 {
			busy = append(busy, c)
		}
		c.mu.Unlock()
	}
	h.mu.Unlock()
	for _, c := range busy {
		go func() { // a machine that takes no message holds up no other
			if err := c.send(ctx, &agentproto.WrapUp{}); err != nil {
				h.cfg.Logger.Warn("couldn't ask a machine to wrap up", "device", c.device.ID, "err", err)
			}
		}()
	}
	h.cfg.Logger.Info("asked machines to answer the calls that wait", "machines", len(busy))
}

// WaitIdle returns once no device has a call running, or when ctx ends (a restart, spec 001
// FR-014a: the running calls are answered before the devices are disconnected).
func (h *Hub) WaitIdle(ctx context.Context) {
	tick := time.NewTicker(20 * time.Millisecond)
	defer tick.Stop()
	for {
		busy := false
		h.mu.Lock()
		for _, c := range h.conns {
			c.mu.Lock()
			busy = busy || len(c.pending) > 0
			c.mu.Unlock()
		}
		h.mu.Unlock()
		if !busy {
			return
		}
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
		}
	}
}

// Close disconnects every device (normal closure, so they reconnect) and marks them offline.
func (h *Hub) Close() {
	h.mu.Lock()
	h.closed = true
	conns := make([]*conn, 0, len(h.conns))
	for _, c := range h.conns {
		conns = append(conns, c)
	}
	h.mu.Unlock()
	for _, c := range conns {
		c.closeWith(ErrDisconnected, agentproto.CloseNormal, "relay shutting down")
		<-c.done
	}
	// Connections that ended just before (a revoked Mac) or are still in their handshake (bounded
	// by its own deadline) finish recording what happened before Close returns.
	h.running.Wait()
}

// steps times one connection's handshake for its log line (FR-220): a Mac gives up on a
// handshake after about 12 s, and the line says where the time of a slow one went. The
// request's arrival is when the
// relay got it (TLS ends at the proxy in front of it).
type steps struct {
	arrived time.Time
	attrs   []any
	user    string
	device  string
}

func (st *steps) mark(name string) {
	st.attrs = append(st.attrs, name+"_ms", time.Since(st.arrived).Milliseconds())
}

// log writes the connection's line; failed says how a handshake that didn't finish ended.
func (st *steps) log(l *slog.Logger, failed string) {
	attrs := []any{"arrived", st.arrived.UTC().Format("15:04:05.000")}
	if st.user != "" {
		attrs = append(attrs, "user", st.user, "device", st.device)
	}
	attrs = append(attrs, st.attrs...)
	if failed != "" {
		attrs = append(attrs, "failed", failed)
	}
	l.Info("machine connection", attrs...)
}

// ServeHTTP accepts an agent WebSocket.
func (h *Hub) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	st := &steps{arrived: time.Now()}
	h.mu.Lock()
	if h.closed {
		h.mu.Unlock()
		http.Error(w, "relay shutting down", http.StatusServiceUnavailable)
		return
	}
	h.running.Add(1)
	h.mu.Unlock()
	defer h.running.Done()
	ws, err := websocket.Accept(w, r, &websocket.AcceptOptions{Subprotocols: []string{agentproto.Subprotocol}})
	if err != nil {
		return // Accept already wrote the HTTP error
	}
	st.mark("upgraded")
	ws.SetReadLimit(agentproto.MaxFrameBytes)
	if ws.Subprotocol() != agentproto.Subprotocol {
		h.refused(r.Context(), store.Device{}, "close 4004: no "+agentproto.Subprotocol+" subprotocol")
		_ = ws.Close(agentproto.CloseUnsupportedVersion, "subprotocol "+agentproto.Subprotocol+" required")
		return
	}
	ctx := r.Context()
	device, hello, err := h.handshake(ctx, ws, st)
	if err != nil {
		var ce closeError
		switch {
		case errors.As(err, &ce):
			h.refused(ctx, ce.device, fmt.Sprintf("close %d: %s", ce.code, ce.what()))
			_ = ws.Close(ce.code, ce.reason)
			st.log(h.cfg.Logger, fmt.Sprintf("close %d: %s", ce.code, ce.what()))
		case errors.Is(err, errHandshakeTimedOut):
			h.refused(ctx, store.Device{}, fmt.Sprintf("close %d: no hello in time", agentproto.CloseHandshakeTimeout))
			st.log(h.cfg.Logger, "no hello in time")
		default:
			h.refused(ctx, store.Device{}, "connection lost during the handshake")
			_ = ws.CloseNow()
			st.log(h.cfg.Logger, "connection lost during the handshake")
		}
		return
	}
	c := h.newConn(ws, device)
	// Whatever happens from here on, even a panic in a callback after the connection was
	// registered, it ends unregistered and done, so Close never waits on it forever.
	defer func() {
		if p := recover(); p != nil {
			h.cfg.Logger.Error("agent connection failed", "device", c.device.ID, "panic", p)
			c.closeWith(ErrDisconnected, websocket.StatusInternalError, "relay error")
		}
		close(c.done)
		h.finish(c)
	}()
	if !h.start(ctx, c, hello, st) {
		st.log(h.cfg.Logger, "ended before it was registered")
		return
	}
	st.log(h.cfg.Logger, "")
	c.run(ctx)
}

var errHandshakeTimedOut = errors.New("handshake timed out")

type closeError struct {
	code   websocket.StatusCode
	reason string
	// event is the reason in the event record, when it differs from the close reason: fixed
	// words for what a stranger's frame could otherwise put there.
	event string
	// device is the Mac the refused hello named, when it is a paired one.
	device store.Device
}

func (e closeError) what() string {
	if e.event != "" {
		return e.event
	}
	return e.reason
}

// refused counts a refused handshake (FR-631), per hour, so a stranger adds no row per attempt.
func (h *Hub) refused(ctx context.Context, d store.Device, detail string) {
	h.cfg.Events.Count(ctx, store.Event{Kind: events.MacRefused, UserID: d.UserID, DeviceID: d.ID, Detail: detail})
}

func (e closeError) Error() string { return fmt.Sprintf("close %d: %s", e.code, e.reason) }

func violation(err error) closeError {
	return closeError{code: agentproto.CloseProtocolViolation, reason: truncate(err.Error())}
}

// truncate keeps a close reason within the WebSocket limit of 123 bytes.
func truncate(s string) string {
	if len(s) > 120 {
		return s[:120]
	}
	return s
}

func (h *Hub) handshake(ctx context.Context, ws *websocket.Conn, st *steps) (store.Device, *agentproto.Hello, error) {
	nonce, err := agentproto.NewNonce()
	if err != nil {
		return store.Device{}, nil, err
	}
	if err := write(ctx, ws, &agentproto.Challenge{Nonce: nonce, ServerTime: h.now().Truncate(time.Second)}); err != nil {
		return store.Device{}, nil, err
	}
	// A timed-out Read would drop the socket without a close code, so a timer closes it with 4006.
	timer := time.AfterFunc(h.cfg.HandshakeTimeout, func() {
		_ = ws.Close(agentproto.CloseHandshakeTimeout, "no hello in time")
	})
	st.mark("challenge")
	typ, data, err := ws.Read(ctx)
	if !timer.Stop() {
		return store.Device{}, nil, errHandshakeTimedOut
	}
	st.mark("hello")
	switch {
	case err != nil:
		return store.Device{}, nil, err
	case typ != websocket.MessageText:
		return store.Device{}, nil, closeError{code: agentproto.CloseProtocolViolation, reason: "text frames only"}
	}
	// Who is this? Only the device ID and the signature are read until the signature verifies;
	// the tool list and state of a stranger's hello are never parsed (FR-092).
	deviceID, signature, err := agentproto.DecodeHelloAuth(data)
	if err != nil {
		ce := violation(err)
		ce.event = "protocol violation before authentication"
		return store.Device{}, nil, ce
	}
	const failed = "authentication failed"
	unknown := closeError{code: agentproto.CloseAuthFailed, reason: failed, event: failed + ": no such Mac paired"}
	device, err := h.store.Device(ctx, deviceID)
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		return store.Device{}, nil, err // a machine told it is unknown forgets the owner's sign-ins
	}
	if err != nil || device.PublicKey == nil {
		return store.Device{}, nil, unknown
	}
	st.user, st.device = device.UserID, device.ID
	if h.suspended(ctx, device.UserID) { // FR-196: refused, with the pairing left alone
		return store.Device{}, nil, closeError{code: agentproto.CloseAuthFailed, reason: suspendedReason, device: device}
	}
	badSignature := closeError{code: agentproto.CloseAuthFailed, reason: failed, event: failed + ": wrong signature", device: device}
	pub, err := x509.ParsePKIXPublicKey(device.PublicKey)
	if err != nil {
		return store.Device{}, nil, badSignature
	}
	ecPub, ok := pub.(*ecdsa.PublicKey)
	if !ok || agentproto.VerifySignature(ecPub, nonce, deviceID, signature) != nil {
		return store.Device{}, nil, badSignature
	}
	msg, err := agentproto.Decode(data)
	if err != nil {
		ce := violation(err)
		ce.device = device
		return store.Device{}, nil, ce
	}
	hello, ok := msg.(*agentproto.Hello)
	if !ok {
		ce := violation(fmt.Errorf("expected hello, got %s", msg.MessageType()))
		ce.device = device
		return store.Device{}, nil, ce
	}
	st.mark("verified")
	return device, hello, nil
}

// start registers the connection, replacing an older one, and sends welcome and notices.
func (h *Hub) start(ctx context.Context, c *conn, hello *agentproto.Hello, st *steps) bool {
	previous, err := h.store.DeviceState(ctx, c.device.ID)
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		h.cfg.Logger.Error("read device state", "device", c.device.ID, "err", err)
	}
	if err := h.store.UpdateDeviceVersions(ctx, c.device.ID, hello.AppVersion, hello.OSVersion); err != nil {
		h.cfg.Logger.Error("update device versions", "device", c.device.ID, "err", err)
	}
	if hello.MachineKind() != c.device.Kind { // a pairing is for one kind of machine (spec 010)
		_ = c.ws.Close(agentproto.CloseProtocolViolation, "machine kind doesn't match the pairing")
		return false
	}
	welcome := &agentproto.Welcome{
		HeartbeatIntervalS: int(h.cfg.HeartbeatInterval / time.Second), ReportsBlocked: h.cfg.ReportsBlocked,
		TellsFinished: h.cfg.CommandFinished != nil && c.device.Kind == store.KindLinux,
	}
	if hello.Name != "" { // the machine's own name for itself (spec 010 FR-1002)
		name, err := h.store.RenameDevice(ctx, c.device.ID, store.CleanDeviceName(hello.Name, c.device.Name))
		if err != nil {
			h.cfg.Logger.Error("rename device", "device", c.device.ID, "err", err)
			name = c.device.Name
		}
		c.device.Name, welcome.Name = name, name
	}
	now := h.now()
	welcome.ServerTime = now.Truncate(time.Second)
	// The tool list already stored is kept unless hello's differs (see conn.save).
	c.state = store.DeviceState{
		DeviceID: c.device.ID, Online: true, ConnectedAt: now, LastSeenAt: now, ToolsJSON: previous.ToolsJSON,
	}
	c.toolsStored = err == nil
	c.setState(hello.State)
	c.setTools(hello.Tools)
	c.logLeftOut(hello.LeftOut)
	c.clientsFeature = hello.Has(agentproto.FeatureClients) && c.device.Kind == store.KindMac // only a Mac lists and removes apps (spec 010)
	c.auditFeature = hello.Has(agentproto.FeatureAudit)
	c.checkpointFeature = c.auditFeature && hello.Has(agentproto.FeatureAuditCheckpoint)
	c.reportPart = hello.Has(agentproto.FeatureReportPart)
	c.receivedFeature = hello.Has(agentproto.FeatureReceived)
	c.tasks = hello.Has(agentproto.FeatureTasks)
	c.loginsFeature = hello.Has(agentproto.FeatureLogins)
	c.wrapUp = hello.Has(agentproto.FeatureWrapUp)
	c.keepAwake = hello.State.KeepAwake

	st.mark("stored")
	err = write(ctx, c.ws, welcome)
	if err != nil {
		_ = c.ws.CloseNow()
		return false
	}
	st.mark("welcome")

	if h.beforeRegister != nil {
		h.beforeRegister()
	}
	h.mu.Lock()
	if h.closed {
		h.mu.Unlock()
		_ = c.ws.Close(agentproto.CloseNormal, "relay shutting down")
		return false
	}
	old := h.conns[c.device.ID]
	h.conns[c.device.ID] = c
	h.mu.Unlock()
	if old != nil {
		old.closeWith(ErrDisconnected, agentproto.CloseReplaced, "replaced by a newer connection")
		st.attrs = append(st.attrs, "replaced", true)
	}
	// The device may have been revoked between the signature check and the registration above;
	// Revoke found no connection to close then, so look again now that there is one (FR-052a).
	switch d, err := h.store.Device(ctx, c.device.ID); {
	case errors.Is(err, store.ErrNotFound), err == nil && d.PublicKey == nil:
		c.closeWith(ErrRevoked, agentproto.CloseRevoked, "device revoked")
		return false
	case err != nil:
		h.cfg.Logger.Error("re-read device", "device", c.device.ID, "err", err)
		c.closeWith(ErrDisconnected, websocket.StatusInternalError, "relay error")
		return false
	}

	c.mu.Lock()
	c.registered = true
	c.mu.Unlock()
	st.mark("registered")
	c.persist(ctx)
	// Likewise an account suspended in that gap: the relay's watcher found no connection to close.
	if h.suspended(ctx, c.device.UserID) {
		c.closeWith(ErrDisconnected, agentproto.CloseAuthFailed, suspendedReason)
		return false
	}
	c.connectedEvent(ctx, hello, previous.StateJSON)
	h.cfg.OnToolsChanged(c.device.UserID)
	c.sendClients(ctx, true) // right after welcome, to an agent that announced the feature
	c.wantLogins(ctx)
	if h.cfg.NoticesOnConnect != nil {
		for _, n := range h.cfg.NoticesOnConnect(ctx, c.device, previous.ConnectedAt) {
			if err := c.send(ctx, n); err != nil {
				h.cfg.Logger.Warn("send notice", "device", c.device.ID, "err", err)
			}
		}
	}
	return true
}

// finish records the connection offline and unregisters it, unless a newer one replaced it.
// The store is written outside the hub lock, so a slow write never stalls Online and Call for
// every other Mac; the device's persist lock, held from the unregistering to the write, keeps
// the order: a newer connection's "online" is always written after this "offline", and a
// replaced connection writes nothing.
func (h *Hub) finish(c *conn) {
	c.failPending()
	c.mu.Lock()
	c.state.Online = false
	revoked := errors.Is(c.closeErr, ErrRevoked)
	c.mu.Unlock()

	l := h.persistLock(c.device.ID)
	l.Lock()
	h.mu.Lock()
	current := h.conns[c.device.ID] == c
	if current {
		delete(h.conns, c.device.ID)
	}
	h.mu.Unlock()
	if current && !revoked { // a revoked device's state no longer matters
		c.save(context.Background())
	}
	l.Unlock()
	c.mu.Lock()
	registered := c.registered
	c.mu.Unlock()
	if registered {
		h.cfg.Events.Record(context.Background(), store.Event{
			Kind: events.MacDisconnected, UserID: c.device.UserID, DeviceID: c.device.ID, Detail: c.endDetail(),
		})
	}
	if current && revoked {
		h.cfg.OnToolsChanged(c.device.UserID)
	}
}

// write sends one frame, bounded by writeTimeout only. The caller's cancellation is dropped on
// purpose: the WebSocket library closes the whole connection when a write's context ends, so a
// Claude request that is cancelled (or an OAuth request that finishes) while its frame is being
// written would disconnect the Owner's Mac.
func write(ctx context.Context, ws *websocket.Conn, m agentproto.Message) error {
	data, err := agentproto.Encode(m)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), writeTimeout)
	defer cancel()
	return ws.Write(ctx, websocket.MessageText, data)
}

type pendingCall struct {
	result chan answer
	// received gets the machine's received, once; receivedOnce, under conn.mu, says it did.
	received     chan struct{}
	receivedOnce bool
	progress     func(*agentproto.Progress)
}

// answer is a result as it arrived.
type answer struct {
	res *agentproto.Result
	d   Delivery
}

// lateCall is a call the relay stopped waiting for, whose answer is still taken (FR-1458).
type lateCall struct {
	tool     string
	deadline time.Time // when the relay stopped waiting
	late     func(LateAnswer)
	received bool // its received came, before or after the deadline
}

type conn struct {
	hub    *Hub
	ws     *websocket.Conn
	device store.Device
	done   chan struct{}
	// leaving closes when the machine says that it restarts for an update: it runs no call it hasn't confirmed by
	// then (FR-014d).
	leaving chan struct{}

	auditFeature bool // the agent announced audit_request and audit (FR-634)
	// the agent announced audit_checkpoint and reads the witness in audit pages (FR-634b)
	checkpointFeature bool
	reportPart        bool   // the agent answers the report part tool (spec 014 FR-1443)
	logins            outbox // sign-ins on their way to this server
	loginsFeature     bool   // a Mac that gives its sign-ins, or a Linux server that takes them
	receivedFeature   bool   // the agent confirms each call it gets (FR-022d)
	wrapUp            bool   // the agent understands wrap_up (FR-014c)
	tasks             bool   // the agent turns long work into tasks and answers for them (FR-1070)

	frames *rate.Limiter // frames the Mac may send (FR-091)

	// Apps with access (FR-190): whether the agent announced the feature, and under clientsMu
	// the last list sent, so lists go out in order and an unchanged one isn't sent again.
	clientsFeature bool
	clientsMu      sync.Mutex
	clientsSent    bool
	clientsSends   int
	lastClients    []agentproto.Client

	mu          sync.Mutex
	pending     map[string]*pendingCall
	late        map[string]*lateCall // timed-out calls, by id, for LateKeep
	state       store.DeviceState
	toolsStored bool  // the store's row holds state.ToolsJSON
	closeErr    error // why calls fail once closed
	finished    bool

	// For the event record (FR-631): whether the connection was registered (so its end is an
	// event), how it ended (the first close code and reason, from either side), the goodbye
	// reason, and the last keep-awake state reported.
	registered bool
	ended      bool
	endCode    websocket.StatusCode
	endReason  string
	goodbye    string
	keepAwake  string
}

func (h *Hub) newConn(ws *websocket.Conn, d store.Device) *conn {
	return &conn{
		hub: h, ws: ws, device: d, done: make(chan struct{}), leaving: make(chan struct{}), pending: map[string]*pendingCall{}, late: map[string]*lateCall{},
		frames: rate.NewLimiter(rate.Every(h.cfg.FrameInterval), h.cfg.FrameBurst),
	}
}

func (c *conn) send(ctx context.Context, m agentproto.Message) error { return write(ctx, c.ws, m) }

// closeWith closes the socket; the first reason given wins.
func (c *conn) closeWith(reason error, code websocket.StatusCode, text string) {
	c.mu.Lock()
	if c.closeErr == nil {
		c.closeErr = reason
	}
	c.noteEnd(code, text)
	c.mu.Unlock()
	go func() { _ = c.ws.Close(code, text) }()
}

// setState takes the machine's state and reports whether its choice to share problem reports
// changed (spec 014).
func (c *conn) setState(s agentproto.State) bool {
	data, err := json.Marshal(s)
	if err != nil {
		return false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	var old agentproto.State
	_ = json.Unmarshal(c.state.StateJSON, &old)
	c.state.StateJSON = data
	return sharing(old) != sharing(s)
}

func sharing(s agentproto.State) bool { return s.ShareReports != nil && *s.ShareReports }

// setTools takes the Mac's tool list and reports whether it differs from the one held.
func (c *conn) setTools(tools []*mcp.Tool) bool {
	if tools == nil {
		tools = []*mcp.Tool{}
	}
	data, err := json.Marshal(tools)
	if err != nil {
		return false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if bytes.Equal(data, c.state.ToolsJSON) {
		return false
	}
	c.state.ToolsJSON = data
	c.toolsStored = false
	return true
}

// logLeftOut says which of the machine's tools the AI doesn't get, and why, in one line: the names are
// the machine's own text, so they are quoted and cut, and of many only the first few are named.
func (c *conn) logLeftOut(tools []agentproto.LeftOutTool) {
	if len(tools) == 0 {
		return
	}
	const named = 5
	var which []string
	for _, t := range tools[:min(len(tools), named)] {
		which = append(which, fmt.Sprintf("%q: %s", truncate(t.Name), truncate(t.Why.Error())))
	}
	c.hub.cfg.Logger.Warn("tools left out: each breaks a rule of the protocol", "user", c.device.UserID,
		"device", c.device.ID, "count", len(tools), "tools", strings.Join(which, "; "))
}

// persist stores the connection's state if it is still the device's registered connection; a
// replaced or finished connection's state is not what the store should show.
func (c *conn) persist(ctx context.Context) {
	l := c.hub.persistLock(c.device.ID)
	l.Lock()
	defer l.Unlock()
	if c.hub.conn(c.device.ID) == c {
		c.save(ctx)
	}
}

// save writes the state row. The tool list (up to 512 KiB) is written only when it changed since
// this connection last stored it; every other frame updates the small columns alone.
func (c *conn) save(ctx context.Context) {
	c.mu.Lock()
	st := c.state
	withTools := !c.toolsStored
	c.toolsStored = true
	c.mu.Unlock()
	var err error
	if !withTools {
		err = c.hub.store.PutDeviceStatus(ctx, st)
	}
	if withTools || errors.Is(err, store.ErrNotFound) { // no row yet: write all of it
		withTools = true
		err = c.hub.store.PutDeviceState(ctx, st)
	}
	if err != nil {
		c.hub.cfg.Logger.Error("store device state", "device", c.device.ID, "err", err)
		if withTools {
			c.mu.Lock()
			c.toolsStored = false
			c.mu.Unlock()
		}
	}
}

// allow counts a frame against the connection's allowance. A result or progress for a call the
// relay is waiting on is free, and so is the result of one it stopped waiting on within
// LateKeep: the relay asked for it, /mcp's own limits and maxLate bound how many there are, and
// the app may answer all its running calls at once (when the Owner turns a capability down). What is counted is what the Mac sends
// unasked: state, tools, goodbye, and results or progress for calls the relay never made.
func (c *conn) allow(msg agentproto.Message) bool {
	var id string
	result := false
	switch m := msg.(type) {
	case *agentproto.Result:
		id, result = m.ID, true
	case *agentproto.Progress:
		id = m.ID
	case *agentproto.Received:
		return c.firstReceived(m.ID) || c.frames.Allow()
	}
	if id != "" {
		c.mu.Lock()
		_, asked := c.pending[id]
		// A late call's one answer was asked for too (counted, many timeouts closed the
		// connection, 2026-11-29); its progress, which nothing waits for, counts (security review
		// 2026-11-29: else a machine could send frames without limit under a late call's id).
		_, late := c.late[id]
		c.mu.Unlock()
		if asked || (late && result) {
			return true
		}
	}
	return c.frames.Allow()
}

// firstReceived notes the machine's received for a call the relay made and reports whether it is
// the first: a second one, or one for a call the relay never made, counts as a frame the machine
// sent unasked.
func (c *conn) firstReceived(id string) bool {
	if !c.receivedFeature {
		return false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if p := c.pending[id]; p != nil {
		if p.receivedOnce {
			return false
		}
		p.receivedOnce = true
		p.received <- struct{}{} // buffered: never blocks
		return true
	}
	if l := c.late[id]; l != nil && !l.received {
		l.received = true
		return true
	}
	return false
}

// run reads frames until the connection ends. Silence longer than OfflineAfter ends it.
func (c *conn) run(ctx context.Context) {
	pingCtx, stopPing := context.WithCancel(ctx)
	defer stopPing()
	go c.ping(pingCtx)
	for {
		rctx, cancel := context.WithTimeout(ctx, c.hub.cfg.OfflineAfter)
		typ, data, d, err := read(rctx, c.ws)
		timedOut := rctx.Err() != nil && ctx.Err() == nil
		cancel()
		if err != nil { // closed, timed out (the library closes the socket), or too big (1009)
			c.endedBy(err, timedOut)
			return
		}
		now := c.hub.now()
		c.mu.Lock()
		c.state.LastSeenAt = now
		c.mu.Unlock()
		if typ != websocket.MessageText {
			c.closeWith(ErrDisconnected, agentproto.CloseProtocolViolation, "text frames only")
			return
		}
		msg, err := agentproto.Decode(data)
		if err != nil {
			c.closeWith(ErrDisconnected, agentproto.CloseProtocolViolation, truncate(err.Error()))
			return
		}
		if !c.allow(msg) {
			c.closeWith(ErrDisconnected, agentproto.CloseProtocolViolation, "too many messages")
			return
		}
		if !c.handle(ctx, msg, d) {
			return
		}
	}
}

// read reads one frame, timing it from its first bytes (the frame's header) to its last.
func read(ctx context.Context, ws *websocket.Conn) (websocket.MessageType, []byte, Delivery, error) {
	typ, r, err := ws.Reader(ctx)
	if err != nil {
		return 0, nil, Delivery{}, err
	}
	began := time.Now()
	data, err := io.ReadAll(r)
	return typ, data, Delivery{Bytes: len(data), TransferMS: time.Since(began).Milliseconds()}, err
}

func (c *conn) handle(ctx context.Context, msg agentproto.Message, d Delivery) bool {
	switch m := msg.(type) {
	case *agentproto.StateUpdate:
		if c.setState(m.State) {
			defer c.hub.cfg.OnSharingChanged(c.device.UserID) // after it is stored
		}
		c.persist(ctx)
		c.keepAwakeChanged(ctx, m.State.KeepAwake)
	case *agentproto.ToolsUpdate:
		c.logLeftOut(m.LeftOut)
		if c.setTools(m.Tools) { // the same list again changes nothing
			c.persist(ctx)
			c.hub.cfg.OnToolsChanged(c.device.UserID)
		}
	case *agentproto.Progress:
		c.mu.Lock()
		p := c.pending[m.ID]
		c.mu.Unlock()
		if p != nil && p.progress != nil {
			p.progress(m)
		}
	case *agentproto.Received:
		if !c.receivedFeature {
			c.closeWith(ErrDisconnected, agentproto.CloseProtocolViolation, "received without the received feature")
			return false
		}
		// allow noted it for the call that waits; one for an unknown call is ignored.
	case *agentproto.Result:
		c.mu.Lock()
		p := c.pending[m.ID]
		delete(c.pending, m.ID)
		late := c.late[m.ID]
		delete(c.late, m.ID)
		if p != nil {
			// Under the lock, so a call timing out now finds it (rememberLate): sent after the
			// unlock it could land where nobody reads (review 2026-11-29). Buffered: never blocks.
			p.result <- answer{res: m, d: d}
		}
		c.mu.Unlock()
		if p == nil && late != nil {
			c.lateAnswer(m, d, late)
		} // unknown or cancelled IDs are ignored
	case *agentproto.Goodbye:
		c.setState(m.State)
		c.mu.Lock()
		c.state.OfflineReason = m.Reason
		first := c.goodbye != agentproto.ReasonUpdating
		c.goodbye = m.Reason
		c.mu.Unlock()
		if first && m.Reason == agentproto.ReasonUpdating {
			close(c.leaving)
		}
		c.keepAwakeChanged(ctx, m.State.KeepAwake)
		if m.Reason == agentproto.ReasonUserDisconnected {
			if err := c.hub.store.RevokeDevice(ctx, c.device.ID, c.hub.now()); err != nil {
				c.hub.cfg.Logger.Error("revoke device", "device", c.device.ID, "err", err)
			} else {
				c.hub.cfg.Events.Record(ctx, store.Event{
					Kind: events.MacUnpaired, UserID: c.device.UserID, DeviceID: c.device.ID,
					Detail: "by Disconnect in the Mac app",
				})
			}
			c.closeWith(ErrRevoked, agentproto.CloseRevoked, "device revoked")
			return false
		}
		c.persist(ctx)
	case *agentproto.RevokeClient:
		if c.device.Kind != store.KindMac { // a server has no list of apps to remove from (spec 010)
			c.closeWith(ErrDisconnected, agentproto.CloseProtocolViolation, "revoke_client from a machine that isn't a Mac")
			return false
		}
		c.revokeClient(ctx, m)
	case *agentproto.CommandFinished:
		if c.device.Kind != store.KindLinux || c.hub.cfg.CommandFinished == nil { // a Mac tells its owner itself
			c.closeWith(ErrDisconnected, agentproto.CloseProtocolViolation, "command_finished from a machine that wasn't asked for it")
			return false
		}
		// A server that tells of short commands, or of very many, fills no Mac's screen.
		if m.Seconds < int(agentproto.LongCommand.Seconds()) || !c.hub.told.Allow(c.device.ID) {
			c.hub.cfg.Logger.Warn("a long command's end wasn't passed on: too short or too many", "device", c.device.ID)
			return true
		}
		go c.hub.cfg.CommandFinished(context.WithoutCancel(ctx), c.device, m) // sending to a slow Mac holds up nothing here
	case *agentproto.AuditRequest:
		if !c.auditFeature {
			c.closeWith(ErrDisconnected, agentproto.CloseProtocolViolation, "audit_request without the audit feature")
			return false
		}
		c.answerAudit(ctx, m)
	case *agentproto.AuditCheckpoint:
		if !c.checkpointFeature {
			c.closeWith(ErrDisconnected, agentproto.CloseProtocolViolation, "audit_checkpoint without the audit_checkpoint feature")
			return false
		}
		c.saveCheckpoint(ctx, m)
	case *agentproto.Logins:
		if !c.givesLogins() {
			c.closeWith(ErrDisconnected, agentproto.CloseProtocolViolation, "logins from a machine that isn't a Mac with the logins feature")
			return false
		}
		c.passLogins(ctx, m)
	case *agentproto.FeedbackSaved:
		// Reports no longer go to the Mac (spec 014, replacing spec 001 FR-692): an older app's
		// note that it saved some changes nothing.
	default:
		c.closeWith(ErrDisconnected, agentproto.CloseProtocolViolation,
			fmt.Sprintf("%s is not an agent message", msg.MessageType()))
		return false
	}
	// A new frame after a goodbye means the Mac is still here, except after one for an update: that is final for the
	// connection, and the machine still answers the calls it has.
	if _, ok := msg.(*agentproto.Goodbye); !ok {
		c.mu.Lock()
		if c.goodbye != agentproto.ReasonUpdating {
			c.state.OfflineReason = ""
		}
		c.mu.Unlock()
	}
	return true
}

func (c *conn) ping(ctx context.Context) {
	t := time.NewTicker(c.hub.cfg.PingInterval)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			pctx, cancel := context.WithTimeout(ctx, c.hub.cfg.PingInterval)
			_ = c.ws.Ping(pctx) // liveness is judged by frames, not pongs
			cancel()
		}
	}
}

func (c *conn) failPending() {
	c.mu.Lock()
	c.finished = true
	if c.closeErr == nil {
		c.closeErr = ErrDisconnected
	}
	c.pending = map[string]*pendingCall{}
	c.late = map[string]*lateCall{}
	c.mu.Unlock()
}

func (c *conn) call(ctx context.Context, id, tool string, args json.RawMessage, deadline time.Duration,
	o CallOptions,
) (*agentproto.Result, Delivery, error) {
	if args == nil {
		args = json.RawMessage(`{}`)
	}
	p := &pendingCall{result: make(chan answer, 1), received: make(chan struct{}, 1), progress: o.Progress}
	c.mu.Lock()
	if c.finished {
		c.mu.Unlock()
		return nil, Delivery{}, ErrDisconnected
	}
	c.pending[id] = p
	c.mu.Unlock()
	defer func() {
		c.mu.Lock()
		delete(c.pending, id)
		c.mu.Unlock()
	}()

	timer := time.NewTimer(deadline)
	defer timer.Stop()
	err := c.send(ctx, &agentproto.Call{ID: id, Tool: tool, Arguments: args, DeadlineMS: deadline.Milliseconds(), Client: o.Client, Origin: o.Origin, Put: o.Put, Task: o.Task && c.tasks})
	if err != nil {
		return nil, Delivery{}, c.failure()
	}
	received := o.Received
	if received == nil {
		received = func() {}
	}
	known := false // whether the machine has the call
	note := func() { known = true; received() }
	if !c.receivedFeature {
		note()
	}
	cancelled, leaving := ctx.Done(), c.leaving
	// noAnswer ends the wait without an answer, after noting a received that came with its end.
	noAnswer := func(err error) (*agentproto.Result, Delivery, error) {
		select {
		case <-p.received:
			note()
		default:
		}
		return nil, Delivery{}, err
	}
	for {
		select {
		case <-p.received:
			if note(); ctx.Err() != nil {
				return nil, Delivery{}, ctx.Err()
			}
		case a := <-p.result:
			if a.d.TransferMS >= slowTransfer.Milliseconds() {
				c.hub.cfg.Logger.Info("answer arrived slowly", "user", c.device.UserID, "device", c.device.ID, "call", id,
					"tool", tool, "bytes", a.d.Bytes, "transfer_ms", a.d.TransferMS)
			}
			return a.res, a.d, nil
		case <-timer.C:
			if ctx.Err() != nil {
				return noAnswer(ctx.Err())
			}
			c.rememberLate(id, tool, p, o.Late)
			c.cancel(id, agentproto.CancelDeadline)
			return noAnswer(ErrTimeout)
		case <-cancelled:
			c.cancel(id, agentproto.CancelClientCancelled)
			if known {
				return nil, Delivery{}, ctx.Err()
			}
			// Nobody waits for the answer any more, but whether the machine has the call is still
			// to be learned, until its deadline: else cancelling at once would make a call that
			// ran look like one that never got there.
			cancelled = nil
		case <-leaving:
			// Frames come in order, so a call that isn't confirmed or answered by now never ran. Only a file's
			// transfer runs without a word: it is waited for, not run twice.
			leaving = nil
			_, _, _ = noAnswer(nil)
			if !known && len(p.result) == 0 && tool != agentproto.TransferTool {
				return nil, Delivery{}, cmp.Or(ctx.Err(), errLeaving)
			}
		case <-c.done:
			return noAnswer(c.failure())
		}
	}
}

// errLeaving: the machine restarts for an update and didn't take the call.
var errLeaving = errors.New("the machine restarts for an update")

// slowTransfer is how long an answer's frame takes to arrive before it is logged.
const slowTransfer = time.Second

// rememberLate keeps a timed-out call's id for LateKeep, so its answer, if it still comes, is
// logged and passed on (FR-1458): in real use a click Claude was told had timed out had
// happened, and a page opened after the deadline was never closed (2026-11-29).
func (c *conn) rememberLate(id, tool string, p *pendingCall, late func(LateAnswer)) {
	now := c.hub.now()
	l := &lateCall{tool: tool, deadline: now, late: late}
	c.mu.Lock()
	l.received = p.receivedOnce
	delete(c.pending, id) // from here on, its answer is a late one
	select {
	case a := <-p.result: // it came as the deadline passed
		c.mu.Unlock()
		c.lateAnswer(a.res, a.d, l)
		return
	default:
	}
	defer c.mu.Unlock()
	if c.finished {
		return
	}
	for k, old := range c.late {
		if now.Sub(old.deadline) > LateKeep {
			delete(c.late, k)
		}
	}
	if len(c.late) < maxLate {
		c.late[id] = l
	}
}

// lateAnswer logs an answer that came after its call's deadline and passes it on.
func (c *conn) lateAnswer(m *agentproto.Result, d Delivery, l *lateCall) {
	after := c.hub.now().Sub(l.deadline)
	if after > LateKeep {
		return
	}
	c.hub.cfg.Logger.Warn("late answer: the machine answered after the deadline", "user", c.device.UserID,
		"device", c.device.ID, "call", m.ID, "tool", l.tool, "late_ms", after.Milliseconds(), "bytes", d.Bytes,
		"transfer_ms", d.TransferMS, "is_error", m.IsError)
	if l.late != nil {
		go func() {
			// Its own goroutine: nothing else would recover a panic, which would end the relay.
			defer func() {
				if p := recover(); p != nil {
					c.hub.cfg.Logger.Error("late answer: passing it on failed", "user", c.device.UserID, "call", m.ID, "panic", p)
				}
			}()
			l.late(LateAnswer{Result: m, Delivery: d, Late: after})
		}()
	}
}

func (c *conn) failure() error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closeErr != nil {
		return c.closeErr
	}
	return ErrDisconnected
}

func (c *conn) cancel(id, reason string) {
	go func() { _ = c.send(context.Background(), &agentproto.Cancel{ID: id, Reason: reason}) }()
}
