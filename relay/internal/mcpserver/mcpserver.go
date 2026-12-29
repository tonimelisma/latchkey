// Package mcpserver is what Claude talks to (contracts/mcp-surface.md): the MCP
// handshake, the tool list (the Mac's last reported tools), and forwarding of Mac tool calls
// through the hub. Every call ends in a tool result; a Mac that cannot answer is explained in
// words, never a protocol error, and every answer carries the Mac's state (FR-065).
package mcpserver

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"net/url"
	"reflect"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/tonimelisma/latchkey/relay/internal/limit"

	"github.com/tonimelisma/latchkey/relay/internal/reportlog"

	"github.com/modelcontextprotocol/go-sdk/auth"
	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/hub"
	"github.com/tonimelisma/latchkey/relay/internal/store"
	"github.com/tonimelisma/latchkey/relay/internal/trace"
	"github.com/tonimelisma/latchkey/relay/internal/transfer"
)

// Options configures the server.
type Options struct {
	Now     func() time.Time
	Logger  *slog.Logger
	Version string // reported in serverInfo
	// SessionTimeout closes a 2025-11-25 session that received no request for this long.
	// Default DefaultSessionTimeout.
	SessionTimeout time.Duration
	// Traces receives each call's full trace (FR-683); nil traces nothing.
	Traces *trace.Store
	// Reports is where problem reports the Owner chose to share go (spec 014); with no
	// developer key or intake, or with the operator's block, no feedback tool is offered.
	Reports ReportsOptions
	// RelayLog is the relay's recent lines per account, for problem reports (FR-1442); nil: none.
	RelayLog *reportlog.Ring
	// PartDeadline is how long a machine's part of a report is waited for; 0: DefaultPartDeadline.
	PartDeadline time.Duration
	// ReportDeadline is how long the feedback tool takes at most to answer (FR-1457); 0: the
	// part deadline and DefaultReportBuild.
	ReportDeadline time.Duration
	// PublicURL is the relay's own address, replaced by a label in reports (FR-1449).
	PublicURL *url.URL
	// Files moves whole files for files_get and files_put; nil offers neither tool.
	Files *transfer.Broker
}

// DefaultSessionTimeout is how long an unused session lives (FR-090).
const DefaultSessionTimeout = 30 * time.Minute

// MaxSessionsPerUser is how many sessions one Owner may hold; one more closes the oldest
// (FR-090). Claude opens a session per conversation at most, and they expire when idle.
const MaxSessionsPerUser = 64

// Users is how many Owners have a server in memory.
func (s *Server) Users() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.users)
}

// Forget drops the Owner's server and closes its sessions: called when the account is deleted or
// Claude's access is removed, so neither leaves anything in memory (FR-090). A later sign-in
// simply builds a new server.
func (s *Server) Forget(userID string) {
	if s.opts.Files != nil {
		s.opts.Files.End(userID, "")
	}
	s.mu.Lock()
	u := s.users[userID]
	delete(s.users, userID)
	s.mu.Unlock()
	if u == nil {
		return
	}
	for ss := range u.server.Sessions() {
		_ = ss.Close()
	}
}

// GrantExtra is the key in auth.TokenInfo.Extra under which the bearer check names the grant
// (the Owner's approval of one app) a request belongs to. The same string as oauth.GrantExtra;
// a test in the server package keeps them equal.
const GrantExtra = "latchkey_grant"

// ClientHostExtra is the key beside it for the host of the app the grant was given to; the same
// string as oauth.ClientHostExtra.
const ClientHostExtra = "latchkey_client_host"

func grantID(r *http.Request) string {
	if info := auth.TokenInfoFromContext(r.Context()); info != nil {
		id, _ := info.Extra[GrantExtra].(string)
		return id
	}
	return ""
}

// ForgetGrant closes the sessions that one of the Owner's apps opened: called when that app's
// access is removed while others keep theirs (FR-191). The Owner's server and every other
// session stay.
func (s *Server) ForgetGrant(userID, grant string) {
	if s.opts.Files != nil && grant != "" {
		s.opts.Files.End(userID, grant)
	}
	s.mu.Lock()
	u := s.users[userID]
	s.mu.Unlock()
	if u == nil || grant == "" {
		return
	}
	u.mu.Lock()
	var ids []string
	for id, g := range u.grants {
		if g == grant {
			ids = append(ids, id)
			delete(u.grants, id)
		}
	}
	u.mu.Unlock()
	for ss := range u.server.Sessions() {
		if slices.Contains(ids, ss.ID()) {
			_ = ss.Close()
		}
	}
}

// noteSession remembers which grant opened a session, and forgets sessions that have ended.
func (s *Server) noteSession(userID, sessionID, grant string) {
	s.mu.Lock()
	u := s.users[userID]
	s.mu.Unlock()
	if u == nil {
		return
	}
	live := map[string]bool{}
	for ss := range u.server.Sessions() {
		live[ss.ID()] = true
	}
	u.mu.Lock()
	defer u.mu.Unlock()
	for id := range u.grants {
		if !live[id] {
			delete(u.grants, id)
		}
	}
	u.grants[sessionID] = grant
}

// sessionWriter watches for the session ID the SDK assigns in answer to a request that opens a
// session.
type sessionWriter struct {
	http.ResponseWriter
	seen func(sessionID string)
	done bool
}

func (w *sessionWriter) note() {
	if w.done {
		return
	}
	w.done = true
	if id := w.Header().Get("Mcp-Session-Id"); id != "" {
		w.seen(id)
	}
}

func (w *sessionWriter) WriteHeader(code int) {
	w.note()
	w.ResponseWriter.WriteHeader(code)
}

func (w *sessionWriter) Write(b []byte) (int, error) {
	w.note()
	return w.ResponseWriter.Write(b)
}

// Flush and Unwrap keep streaming responses working through the wrapper.
func (w *sessionWriter) Flush() {
	w.note()
	if f, ok := w.ResponseWriter.(http.Flusher); ok {
		f.Flush()
	}
}

func (w *sessionWriter) Unwrap() http.ResponseWriter { return w.ResponseWriter }

// makeRoom closes the Owner's oldest sessions when a new one would exceed MaxSessionsPerUser.
// The SDK lists a server's sessions oldest first; the per-request sessions of the stateless
// protocol have no ID and are left alone.
func (s *Server) makeRoom(userID string) {
	s.mu.Lock()
	u := s.users[userID]
	s.mu.Unlock()
	if u == nil {
		return
	}
	var live []*mcp.ServerSession
	for ss := range u.server.Sessions() {
		if ss.ID() != "" {
			live = append(live, ss)
		}
	}
	for i := 0; i <= len(live)-MaxSessionsPerUser; i++ {
		_ = live[i].Close()
	}
}

// Server is an http.Handler for /mcp. It must sit behind auth.RequireBearerToken, whose
// TokenInfo.UserID names the Owner.
type Server struct {
	store     *store.Store
	hub       *hub.Hub
	opts      Options
	stateful  *mcp.StreamableHTTPHandler // 2025-11-25 and older: sessions, list_changed
	stateless *mcp.StreamableHTTPHandler // 2026-07-28 and newer

	mu    sync.Mutex
	users map[string]*userServer

	// sdkLog is the relay's logger for the MCP SDK: warnings and errors only, so its lines per
	// request and session ("server connecting", "session connected") stay out (FR-635).
	sdkLog *slog.Logger

	// loadTools reads the tools an Owner's server offers (ownerTools); a field so a test can
	// interleave two syncs.
	loadTools func(ctx context.Context, userID string) []*mcp.Tool

	// reportsKick wakes the report sender after a report is filed (spec 014).
	reportsKick chan struct{}
	// reportRate bounds how many reports one account files an hour (security review 2026-11-25:
	// each one reads a day of the trace and asks the machines).
	reportRate *limit.Keyed
}

// userServer is one Owner's MCP server; its tool list is the union of that Owner's machines'
// tools (spec 010).
type userServer struct {
	mu     sync.Mutex
	server *mcp.Server
	tools  map[string]*mcp.Tool // tools currently registered
	grants map[string]string    // session ID → the grant that opened it, where the token named one
}

// New creates the server.
func New(st *store.Store, h *hub.Hub, opts Options) *Server {
	if opts.Now == nil {
		opts.Now = time.Now
	}
	if opts.Logger == nil {
		opts.Logger = slog.Default()
	}
	if opts.Version == "" {
		opts.Version = "dev"
	}
	if opts.SessionTimeout <= 0 {
		opts.SessionTimeout = DefaultSessionTimeout
	}
	s := &Server{
		store: st, hub: h, opts: opts, users: map[string]*userServer{}, sdkLog: sdkLogger(opts.Logger),
		reportsKick: make(chan struct{}, 1), reportRate: limit.NewKeyed(MaxReportsPerHour, time.Hour/MaxReportsPerHour),
	}
	s.loadTools = s.ownerTools
	sdkLog := s.sdkLog
	// An idle session is closed by the SDK (its next request gets 404 and the client starts a new
	// one, as the MCP transport specifies); without this, sessions lived until restart.
	// The SDK's own DNS rebinding guard is replaced by hostAllowed, which also accepts the relay's
	// own public host on a loopback connection (a proxy on the same machine).
	s.stateful = mcp.NewStreamableHTTPHandler(s.serverFor, &mcp.StreamableHTTPOptions{
		Logger: sdkLog, SessionTimeout: opts.SessionTimeout, DisableLocalhostProtection: true,
	})
	s.stateless = mcp.NewStreamableHTTPHandler(s.serverFor, &mcp.StreamableHTTPOptions{
		Logger: sdkLog, Stateless: true, DisableLocalhostProtection: true,
		// The request is the whole call here, and closing it is how a client stops the call: the
		// machine is told at once (FR-093a). Without this the SDK keeps the call going.
		PropagateRequestCancellation: true,
	})
	return s
}

// hostAllowed is the DNS rebinding guard (MCP security best practices, "local MCP server
// compromise"): a request that arrives on a loopback address must name a loopback host or the
// relay's own public host. The SDK's guard allowed only loopback hosts, so a relay behind a proxy
// on the same machine would refuse every MCP call.
func (s *Server) hostAllowed(r *http.Request) bool {
	local, ok := r.Context().Value(http.LocalAddrContextKey).(net.Addr)
	if !ok || local == nil || !isLoopback(local.String()) || isLoopback(r.Host) {
		return true
	}
	return s.opts.PublicURL != nil && strings.EqualFold(hostOnly(r.Host), s.opts.PublicURL.Hostname())
}

func hostOnly(hostport string) string {
	if h, _, err := net.SplitHostPort(hostport); err == nil {
		return h
	}
	return strings.Trim(hostport, "[]")
}

func isLoopback(hostport string) bool {
	h := hostOnly(hostport)
	if strings.EqualFold(h, "localhost") {
		return true
	}
	ip := net.ParseIP(h)
	return ip != nil && ip.IsLoopback()
}

// firstStatelessVersion is the first protocol version without sessions. The SDK serves it only
// from a stateless handler, while Claude's hosted client still uses 2025-11-25 sessions, so
// requests are routed by the version header that newer clients send on every request.
const firstStatelessVersion = "2026-07-28"

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if !s.hostAllowed(r) {
		http.Error(w, fmt.Sprintf("Forbidden: invalid Host header %q", r.Host), http.StatusForbidden)
		return
	}
	if v := r.Header.Get("MCP-Protocol-Version"); v >= firstStatelessVersion {
		s.stateless.ServeHTTP(w, r)
		return
	}
	if r.Method == http.MethodPost && r.Header.Get("Mcp-Session-Id") == "" {
		id := userID(r)
		s.makeRoom(id) // this request opens a session
		if grant := grantID(r); grant != "" {
			w = &sessionWriter{ResponseWriter: w, seen: func(session string) { s.noteSession(id, session, grant) }}
		}
	}
	s.stateful.ServeHTTP(w, r)
}

// sdkLogger keeps the SDK's per-request and per-session INFO and DEBUG lines out of the relay
// log, and its warnings and errors in.
func sdkLogger(l *slog.Logger) *slog.Logger {
	return slog.New(levelFilter{l.Handler(), slog.LevelWarn})
}

type levelFilter struct {
	slog.Handler
	min slog.Level
}

func (f levelFilter) Enabled(ctx context.Context, l slog.Level) bool {
	return l >= f.min && f.Handler.Enabled(ctx, l)
}

func (f levelFilter) WithAttrs(a []slog.Attr) slog.Handler {
	return levelFilter{f.Handler.WithAttrs(a), f.min}
}

func (f levelFilter) WithGroup(n string) slog.Handler {
	return levelFilter{f.Handler.WithGroup(n), f.min}
}

func userID(r *http.Request) string {
	if info := auth.TokenInfoFromContext(r.Context()); info != nil {
		return info.UserID
	}
	return ""
}

func (s *Server) serverFor(r *http.Request) *mcp.Server {
	id := userID(r)
	if id == "" {
		return nil
	}
	return s.user(r.Context(), id).server
}

func (s *Server) user(ctx context.Context, id string) *userServer {
	s.mu.Lock()
	u, ok := s.users[id]
	if !ok {
		u = &userServer{
			server: mcp.NewServer(&mcp.Implementation{Name: "latchkey", Title: "Latchkey", Version: s.opts.Version},
				&mcp.ServerOptions{
					Logger: s.sdkLog, Instructions: instructions, Capabilities: s.capabilities(),
					// Tools and instructions differ by Owner; the SDK's default is "public" (FR-062b).
					SetCacheable: func(_ context.Context, _ mcp.Request, c *mcp.Cacheable) { c.CacheScope = "private" },
				}),
			tools: map[string]*mcp.Tool{}, grants: map[string]string{},
		}
		u.server.AddReceivingMiddleware(u.tellTools)
		u.server.AddReceivingMiddleware(hideFileTools)
		u.server.AddReceivingMiddleware(s.logToolLists(id))
		s.offerTasks(u.server, id)
		s.users[id] = u
	}
	s.mu.Unlock()
	if !ok {
		s.syncTools(ctx, id, u)
	}
	return u
}

// ToolsChanged reloads the user's Mac tools from the store; connected sessions are notified
// with notifications/tools/list_changed (FR-062).
func (s *Server) ToolsChanged(userID string) {
	s.mu.Lock()
	u, ok := s.users[userID]
	s.mu.Unlock()
	if ok {
		s.syncTools(context.Background(), userID, u)
	}
}

// ownerTools is the union of the Owner's machines' stored tools, plus the machines tool (spec 010).
func (s *Server) ownerTools(ctx context.Context, userID string) []*mcp.Tool {
	ms := s.machines(ctx, userID)
	return mergedTools(ms, s.sharing(ms))
}

// syncTools makes the Owner's server offer exactly the merged tool list. The lock is taken
// before the list is read: two syncs then apply their lists in the order they read them, so an
// older list can never overwrite a newer one.
func (s *Server) syncTools(ctx context.Context, userID string, u *userServer) {
	u.mu.Lock()
	defer u.mu.Unlock()
	want := map[string]*mcp.Tool{}
	for _, t := range s.loadTools(ctx, userID) {
		want[t.Name] = t
	}
	var gone []string
	for name := range u.tools {
		if _, ok := want[name]; !ok {
			gone = append(gone, name)
		}
	}
	var added []string
	first := len(u.tools) == 0
	defer func() {
		// The first list is the relay starting or the first machine pairing, not a change.
		if !first && len(added)+len(gone) > 0 {
			slices.Sort(added)
			slices.Sort(gone)
			s.opts.Logger.Info("tool list changed", "user", userID, "tools", len(u.tools),
				"added", strings.Join(added, ","), "removed", strings.Join(gone, ","))
		}
	}()
	if len(gone) > 0 {
		u.server.RemoveTools(gone...)
		for _, name := range gone {
			delete(u.tools, name)
		}
	}
	for name, t := range want {
		if old, ok := u.tools[name]; (ok && reflect.DeepEqual(old, t)) || (agentproto.IsFileTool(name) && s.opts.Files == nil) {
			continue
		}
		handler := s.forward(userID, t.Name)
		switch name {
		case agentproto.RelayToolMachines:
			handler = s.listMachines(userID)
		case agentproto.RelayToolFeedback:
			handler = s.fileFeedback(userID)
		case agentproto.ToolFilesGet:
			handler = s.getFile(userID)
		case agentproto.ToolFilesPut:
			handler = s.putFile(userID)
		}
		if err := addToolSafely(u.server, t, handler); err != nil {
			s.opts.Logger.Error("machine tool left out", "user", userID, "tool", name, "err", err)
			continue
		}
		if _, had := u.tools[name]; !had {
			added = append(added, name)
		}
		u.tools[name] = t
	}
}

// logToolLists logs each tool list a client reads (FR-062a): with the changes syncTools logs, it
// tells whether a chat without a tool was given a list without it, or never read the list again.
func (s *Server) logToolLists(userID string) mcp.Middleware {
	return func(next mcp.MethodHandler) mcp.MethodHandler {
		return func(ctx context.Context, method string, req mcp.Request) (mcp.Result, error) {
			res, err := next(ctx, method, req)
			if list, ok := res.(*mcp.ListToolsResult); ok && err == nil {
				s.opts.Logger.Info("tool list read", "user", userID, "tools", len(list.Tools), "more", list.NextCursor != "")
			}
			return res, err
		}
	}
}

// addToolSafely backs up agentproto.SoundTools: should the SDK still panic on a tool, the
// tool is left out instead of the panic unwinding through the hub or an MCP request.
func addToolSafely(srv *mcp.Server, t *mcp.Tool, h mcp.ToolHandler) error {
	return agentproto.TryAddTool(srv, t, h)
}

func errorResult(text string) *mcp.CallToolResult {
	return &mcp.CallToolResult{IsError: true, Content: []mcp.Content{&mcp.TextContent{Text: text}}}
}

// listMachines answers the relay's machines tool (spec 010 FR-1006).
func (s *Server) listMachines(userID string) mcp.ToolHandler {
	return func(ctx context.Context, req *mcp.CallToolRequest) (*mcp.CallToolResult, error) {
		start := s.opts.Now()
		ms := s.machines(ctx, userID)
		result, outcome := errorResult(neverPairedText), store.OutcomeError
		if len(ms) > 0 {
			if !filesFor(req) {
				ms = withoutFileTools(ms)
			}
			result, outcome = machinesResult(ms, s.opts.Now()), store.OutcomeOK
		}
		s.trace(userID, start, agentproto.NewCallID(), surface(req), agentproto.RelayToolMachines, req, result, outcome)
		return result, nil
	}
}

// forward sends a machine tool call through the hub to the machine the call names, or the only
// one that can run it (spec 010). The hub bounds it by that machine's deadline for the
// tool.
func (s *Server) forward(userID, toolName string) mcp.ToolHandler {
	return func(ctx context.Context, req *mcp.CallToolRequest) (*mcp.CallToolResult, error) {
		return s.run(ctx, req, userID, toolName, step{}).result, nil
	}
}

// step is what files_put adds to a call: the machine its file is on, and the relay's part.
type step struct {
	device string
	put    *agentproto.Put
}

// ran is a call that ended: what the app gets, and, when a machine answered, which and what.
type ran struct {
	result  *mcp.CallToolResult
	device  string
	machine *agentproto.Result
}

// run is one call of a machine tool, audited and traced.
func (s *Server) run(ctx context.Context, req *mcp.CallToolRequest, userID, toolName string, st step) ran {
	start := s.opts.Now()
	callID := agentproto.NewCallID() // made here, so a call that never reaches a machine has one too (FR-632)
	client := surface(req)           // the same name in the call and in the audit (FR-637)
	origin := originOf(req)
	ms := s.machines(ctx, userID)
	if len(ms) == 0 {
		s.audit(ctx, userID, "", callID, client, toolName, store.OutcomeOffline, start)
		result := errorResult(neverPairedText)
		s.trace(userID, start, callID, client, toolName, req, result, store.OutcomeOffline)
		return ran{result: result}
	}
	named, args := takeRelayArguments(req.Params.Arguments)
	m, refusal := choose(ms, toolName, named, start)
	if st.device != "" {
		m, refusal = offering(ms, toolName, st.device)
	}
	if refusal != "" {
		s.audit(ctx, userID, "", callID, client, toolName, store.OutcomeError, start)
		result := errorResult(refusal)
		if s.sharing(ms) {
			s.noteCall(ctx, userID, sessionOf(req), client, callID, toolName, store.OutcomeError, result, "", false)
		}
		s.trace(userID, start, callID, client, toolName, req, result, store.OutcomeError)
		return ran{result: result}
	}
	d := m.Device
	deadline := agentproto.ToolDeadline(m.tool(toolName))
	session := sessionOf(req)
	// FR-022b: the row exists before the machine gets the call, so a relay that stops mid-call
	// still has every call a machine ran. FR-022d: it is offline until the machine is known
	// to have the call, so a call the machine never got isn't expected in its log.
	row := s.auditStart(ctx, userID, d.ID, callID, client, toolName, start)
	received := false
	turned := taskOf(ctx) // where a task goes; nil when the app takes none
	res, delivery, err := s.hub.CallWithID(ctx, d.ID, callID, toolName, args, deadline, hub.CallOptions{
		Task: turned != nil, Client: client, Origin: origin, Put: st.put, Progress: progressFunc(ctx, req),
		Received: func() {
			received = true
			s.auditReceived(ctx, row, userID, callID)
		},
		// A late answer is the call's real outcome: the trace keeps it, so a report shows the
		// action ran though Claude was told it timed out (FR-1458).
		Late: func(l hub.LateAnswer) {
			s.traceLate(userID, start, callID, client, origin, toolName, d.Name, session, req.Params.Arguments, deadline, l)
		},
	})
	var result *mcp.CallToolResult
	outcome := store.OutcomeOK
	switch {
	case errors.Is(err, hub.ErrOffline):
		now := s.opts.Now()
		for _, fresh := range s.machines(ctx, userID) { // re-read: the machine may have just said goodbye
			if fresh.Device.ID == d.ID {
				m = fresh
			}
		}
		result, outcome = errorResult(offlineText(m, now)), store.OutcomeOffline
		if others := othersLine(ms, d.ID, now); others != "" {
			appendStatusLine(result, others)
		}
	case errors.Is(err, hub.ErrTimeout):
		result, outcome = errorResult(timeoutText(d.Name, deadline)), store.OutcomeTimeout
	case errors.Is(err, hub.ErrRevoked):
		result, outcome = errorResult(revokedText(d.Name)), store.OutcomeError
	case errors.Is(err, hub.ErrDisconnected):
		result, outcome = errorResult(disconnectedText(d.Name)), store.OutcomeError
	case err != nil: // the client went away
		result, outcome = errorResult("The request was cancelled."), store.OutcomeError
	default:
		result = toResult(d.Name, res)
		if result.IsError {
			outcome = store.OutcomeError
		}
		if turned != nil && res.Task != nil {
			turned.become(d.ID, res.Task)
			s.opts.Logger.Info("a call became a task", "user", userID, "device", d.ID, "call", callID, "tool", toolName, "task", res.Task.ID)
		}
		// The machine answered: add its state, read after the call so it is current (FR-065),
		// and the other machines (spec 010 FR-1009).
		now := s.opts.Now()
		fresh := s.machines(ctx, userID)
		line := statusLine(d.Name, d.Kind, nil)
		for _, f := range fresh {
			if f.Device.ID == d.ID {
				line = statusLine(f.Device.Name, f.Device.Kind, f.State)
			}
		}
		if others := othersLine(fresh, d.ID, now); others != "" {
			line += "\n" + others
		}
		appendStatusLine(result, line)
	}
	if err != nil && !received && outcome != store.OutcomeOffline {
		s.opts.Logger.Info("a call got no answer, and the machine never confirmed it", "user", userID,
			"device", d.ID, "call", callID, "tool", toolName, "ended", outcome)
		outcome = store.OutcomeOffline
	}
	if s.sharing(ms) {
		trouble := ""
		if res != nil {
			trouble = res.Trouble
		}
		s.noteCall(ctx, userID, session, client, callID, toolName, outcome, result, trouble,
			errors.Is(err, hub.ErrRevoked) || (err != nil && ctx.Err() != nil))
	}
	s.auditFinish(ctx, row, userID, d.ID, callID, client, toolName, outcome, start)
	s.traceLine(userID, start, req.Params.Arguments, session, result, trace.Line{
		Machine: d.Name, Tool: toolName, CallID: callID, Client: client, Origin: origin, Outcome: outcome,
		AnswerBytes: delivery.Bytes, TransferMS: delivery.TransferMS,
	})
	return ran{result: result, device: d.ID, machine: res}
}

// traceLate adds the line of a machine's answer that came after the deadline (FR-1458): under
// the call's id and start, in its session, with the answer as Claude would have got it.
func (s *Server) traceLate(userID string, start time.Time, callID, client string, origin *agentproto.Origin,
	tool, machine, session string, args json.RawMessage, deadline time.Duration, l hub.LateAnswer,
) {
	result := toResult(machine, l.Result)
	s.traceLine(userID, start, args, session, result, trace.Line{
		Machine: machine, Tool: tool, CallID: callID, Client: client, Origin: origin, Outcome: trace.OutcomeLate,
		AnswerBytes: l.Delivery.Bytes, TransferMS: l.Delivery.TransferMS, LateMS: l.Late.Milliseconds(),
		DurationMS: (deadline + l.Late).Milliseconds(),
	})
}

// toResult converts the machine's result into an MCP result without interpreting it.
func toResult(name string, res *agentproto.Result) *mcp.CallToolResult {
	raw := map[string]json.RawMessage{"content": res.Content}
	if res.StructuredContent != nil {
		raw["structuredContent"] = res.StructuredContent
	}
	data, err := json.Marshal(raw)
	var out mcp.CallToolResult
	if err == nil {
		err = json.Unmarshal(data, &out)
	}
	if err != nil || out.Content == nil {
		return errorResult(unreadableText(name))
	}
	out.IsError = res.IsError
	return &out
}

func progressFunc(ctx context.Context, req *mcp.CallToolRequest) func(*agentproto.Progress) {
	token := req.Params.GetProgressToken()
	if token == nil {
		return nil
	}
	return func(p *agentproto.Progress) {
		params := &mcp.ProgressNotificationParams{ProgressToken: token, Progress: p.Progress, Message: p.Message}
		if p.Total != nil {
			params.Total = *p.Total
		}
		_ = req.Session.NotifyProgress(ctx, params)
	}
}

// surface is the Claude app's name from the session's initialize, cleaned (FR-022a); "" when
// the client sent none.
func surface(req *mcp.CallToolRequest) string {
	if info := req.ClientInfo(); info != nil {
		return cleanText(info.Name, maxSurfaceRunes)
	}
	return ""
}

// maxSurfaceRunes caps the audit log's "surface" (FR-022a).
const maxSurfaceRunes = 64

// audit records the call, whatever its outcome (FR-022). The write doesn't end with the request:
// a client that went away still leaves its call in the audit.
func (s *Server) audit(ctx context.Context, userID, deviceID, callID, surface, tool, outcome string, start time.Time) {
	err := s.store.AddAudit(context.WithoutCancel(ctx), store.AuditEntry{
		UserID: userID, DeviceID: deviceID, At: start.UTC(), Tool: tool, Surface: surface,
		Outcome: outcome, Duration: s.opts.Now().Sub(start), CallID: callID,
	})
	if err != nil {
		s.opts.Logger.Error("audit", "user", userID, "call", callID, "err", err)
	}
}

// auditStart writes a call's row before it is sent to a machine (FR-022b), as offline: that is
// what the call was if the relay never learns that the machine got it (FR-022d). It returns 0
// when the write failed; auditFinish then adds the row instead.
func (s *Server) auditStart(ctx context.Context, userID, deviceID, callID, surface, tool string, start time.Time) int64 {
	id, err := s.store.StartAudit(context.WithoutCancel(ctx), store.AuditEntry{
		UserID: userID, DeviceID: deviceID, At: start.UTC(), Tool: tool, Surface: surface,
		Outcome: store.OutcomeOffline, CallID: callID,
	})
	if err != nil {
		s.opts.Logger.Error("audit", "user", userID, "call", callID, "err", err)
		return 0
	}
	return id
}

// auditReceived marks the row auditStart wrote as one the machine has (FR-022d): an error until
// its answer, which is what the call was if the relay stops before that.
func (s *Server) auditReceived(ctx context.Context, row int64, userID, callID string) {
	if row == 0 {
		return
	}
	if err := s.store.AuditReceived(context.WithoutCancel(ctx), row); err != nil {
		s.opts.Logger.Error("audit", "user", userID, "call", callID, "err", err)
	}
}

// auditFinish sets the outcome and duration of the row auditStart wrote.
func (s *Server) auditFinish(ctx context.Context, row int64, userID, deviceID, callID, surface, tool, outcome string, start time.Time) {
	if row == 0 {
		s.audit(ctx, userID, deviceID, callID, surface, tool, outcome, start)
		return
	}
	if err := s.store.FinishAudit(context.WithoutCancel(ctx), row, outcome, s.opts.Now().Sub(start)); err != nil {
		s.opts.Logger.Error("audit", "user", userID, "call", callID, "err", err)
	}
}

// trace writes a call that reached no machine to the account's trace (FR-683): the arguments
// exactly as Claude sent them (the machine argument included), and the content Claude gets, as
// it gets it. Writing never fails the call.
func (s *Server) trace(userID string, start time.Time, callID, client, tool string, req *mcp.CallToolRequest, result *mcp.CallToolResult, outcome string) {
	var args json.RawMessage
	if req != nil && req.Params != nil {
		args = req.Params.Arguments
	}
	s.traceLine(userID, start, args, sessionOf(req), result, trace.Line{
		Tool: tool, CallID: callID, Client: client, Origin: originOf(req), Outcome: outcome,
	})
}

// traceLine writes an action's line: l with the arguments, the result, and, unless l has one,
// the duration until now.
func (s *Server) traceLine(userID string, start time.Time, args json.RawMessage, session string, result *mcp.CallToolResult, l trace.Line) {
	if s.opts.Traces == nil {
		return
	}
	content, err := trace.Marshal(result.Content)
	if err != nil {
		s.opts.Logger.Error("trace: the result couldn't be written as JSON", "user", userID, "call", l.CallID, "err", err)
		content = trace.String("(the result couldn't be written as JSON)")
	}
	l.Kind, l.Arguments, l.Result, l.IsError, l.Session = trace.KindAction, trace.JSONOrString(args), content, result.IsError, session
	if l.DurationMS == 0 {
		l.DurationMS = s.opts.Now().Sub(start).Milliseconds()
	}
	s.opts.Traces.Append(userID, start, l)
}

// sessionOf is the chat a call came in on (spec 014 FR-1441, FR-1441a): its connector session,
// or, under the protocol without sessions (2026-07-28), the chat Claude's app names in the call's
// `_meta` (anthropicChatKey), as a hash of it; "" when neither is there.
func sessionOf(req *mcp.CallToolRequest) string {
	if req == nil {
		return ""
	}
	named := func(key string) string {
		if req.Params == nil {
			return ""
		}
		v, _ := req.Params.Meta[key].(string)
		if v == "" || len(v) > maxChatName {
			return ""
		}
		sum := sha256.Sum256([]byte(v))
		return namedChatPrefix + hex.EncodeToString(sum[:12])
	}
	if chat := named(agentproto.ChatMetaKey); chat != "" {
		return chat // before the session: one connection can serve several chats
	}
	if req.Session != nil {
		if id := req.Session.ID(); id != "" {
			return id
		}
	}
	return named(anthropicChatKey)
}

// anthropicChatKey is the `_meta` key Claude's apps put on a call of the protocol without sessions
// to name its chat. Anthropic doesn't document it; it was seen on most of claude.ai's calls and
// some of Claude Code's (research 2026-11-29), so a call without it falls back to the app's
// calls (FR-1441b). Only a hash is kept, never the app's own value.
const anthropicChatKey = "com.anthropic/session"

// namedChatPrefix marks a chat found by anthropicChatKey, in the trace and in a report's "how".
const namedChatPrefix = "chat:"

// maxChatName bounds the value taken as a chat's name: an opaque id, not a document.
const maxChatName = 512
