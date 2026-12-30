// Package agentproto defines the messages of the Mac app ↔ relay agent protocol, v1
// (docs/design/contracts/agent-protocol.md).
package agentproto

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// Subprotocol is the WebSocket subprotocol the agent must request.
const Subprotocol = "latchkey.v1"

// MaxFrameBytes is the largest frame either side accepts; larger frames close with 1009.
const MaxFrameBytes = 4 << 20

// Limits on a tool list (hello and tools messages): larger lists are a protocol violation.
const (
	MaxTools      = 256
	MaxToolsBytes = 512 << 10 // the list's JSON
)

// RelayToolLaptopStatus is answered by the relay itself; a Mac tool must not use the name.
const RelayToolLaptopStatus = "laptop_status"

// RelayToolMachines is the relay's list of the Owner's machines (spec 010 FR-1006); no agent may
// offer a tool of that name.
const RelayToolMachines = "machines"

// MachineArgument is the input property the relay adds to every machine tool to name the machine
// (spec 010); no agent may define it.
const MachineArgument = "machine"

// CallerArgument is the input property the relay adds to every tool for Claude to say who is
// calling (FR-637a); no agent may define it. Not "from": mail, calendar, maps and files have one.
const CallerArgument = "caller"

// MaxCaller is how many characters of a caller are kept.
const MaxCaller = 200

// Machine kinds (Hello.Kind).
const (
	KindMac   = "mac"
	KindLinux = "linux"
)

// Close codes from the contract.
const (
	CloseNormal             = 1000
	CloseMessageTooBig      = 1009
	CloseAuthFailed         = 4001 // the machine or its key isn't known, or ReasonSuspended
	CloseRevoked            = 4002
	CloseReplaced           = 4003
	CloseUnsupportedVersion = 4004
	CloseProtocolViolation  = 4005
	CloseHandshakeTimeout   = 4006
)

var (
	// ErrProtocolViolation means the peer sent something the contract forbids (close 4005).
	ErrProtocolViolation = errors.New("agent protocol violation")
	// ErrBadSignature means the hello signature does not verify (close 4001).
	ErrBadSignature = errors.New("bad agent signature")
)

// Type is a message's "type" field.
type Type string

// Message types.
const (
	TypeChallenge Type = "challenge"
	TypeHello     Type = "hello"
	TypeWelcome   Type = "welcome"
	TypeState     Type = "state"
	TypeTools     Type = "tools"
	TypeProgress  Type = "progress"
	TypeResult    Type = "result"
	TypeGoodbye   Type = "goodbye"
	TypeCall      Type = "call"
	TypeCancel    Type = "cancel"
	TypeNotice    Type = "notice"
	// Added 2026-10-25 (FR-190 to FR-192): sent and understood only when the agent's hello
	// lists FeatureClients.
	TypeClients      Type = "clients"
	TypeRevokeClient Type = "revoke_client"
	// Linux server → relay, only after a welcome with TellsFinished: a long command ended (FR-1037).
	TypeCommandFinished Type = "command_finished"
	// Relay → machine, only when the hello lists FeatureWrapUp: answer the calls that wait for long work now.
	TypeWrapUp Type = "wrap_up"
)

// FeatureWrapUp in Hello.Features says the machine understands wrap_up.
const FeatureWrapUp = "wrap_up"

// Types of the Mac's sign-ins for a Linux server's browser (docs/design/contracts/agent-protocol.md),
// sent and understood only when the agent's hello lists FeatureLogins.
const (
	TypeLoginsWanted Type = "logins_wanted" // relay → Mac: a Linux server with the browser on is online
	TypeLogins       Type = "logins"        // Mac → relay → container: every sign-in the Mac holds
)

// FeatureLogins in Hello.Features: a Mac that gives its sign-ins, or a Linux server that takes them.
const FeatureLogins = "logins"

// FeatureClients in Hello.Features says the agent understands clients and revoke_client.
const FeatureClients = "clients"

// MaxClients is the most entries a clients message holds.
const MaxClients = 50

// RedirectThisComputer is Client.Redirect for an approval sent back to a loopback address.
const RedirectThisComputer = "this computer"

// AllTypes lists every message type in the contract.
var AllTypes = []Type{
	TypeChallenge, TypeHello, TypeWelcome, TypeState, TypeTools, TypeProgress,
	TypeResult, TypeGoodbye, TypeCall, TypeCancel, TypeNotice, TypeClients, TypeRevokeClient,
	TypeAuditRequest, TypeAudit, TypeFeedback, TypeFeedbackSaved, TypeAuditCheckpoint, TypeAuditCheckpointSaved,
	TypeReceived, TypeLoginsWanted, TypeLogins, TypeCommandFinished, TypeWrapUp,
}

// Message is any protocol message.
type Message interface {
	MessageType() Type
}

// State is the Mac's reported condition, sent in hello, state, and goodbye.
type State struct {
	BatteryPercent   int     `json:"battery_percent"`
	PowerSource      string  `json:"power_source"`
	Charging         bool    `json:"charging"`
	TimeRemainingMin *int    `json:"time_remaining_min"`
	ThermalState     string  `json:"thermal_state"`
	LowPowerMode     bool    `json:"low_power_mode"`
	LidClosed        *bool   `json:"lid_closed"`
	TimeZone         *string `json:"time_zone"`
	KeepAwake        string  `json:"keep_awake"`
	// UptimeS is how long a Linux server has been up, in seconds (spec 010); a Mac leaves it out.
	UptimeS *int64 `json:"uptime_s,omitempty"`
	// ScreenLocked is whether a Mac's screen is locked (FR-671); left out when not known.
	ScreenLocked *bool `json:"screen_locked,omitempty"`
	// HasBattery is false for a Mac with no battery (a desktop or a virtual Mac), whose
	// BatteryPercent means nothing then (FR-065a); left out by a Mac that has one, and by older apps.
	HasBattery *bool `json:"has_battery,omitempty"`
	// ShareReports is the Owner's choice to send problem reports to Latchkey's developer (spec
	// 014 FR-1400, FR-1403); left out by an app that doesn't offer it.
	ShareReports *bool `json:"share_reports,omitempty"`
	// Health is the machine's room and load (FR-065b); left out when it couldn't be read.
	Health     *Health   `json:"health,omitempty"`
	ObservedAt time.Time `json:"observed_at"`
}

// Health is how much room a machine has and how busy it is (FR-065b). What isn't known is left out.
type Health struct {
	Disks            []Disk   `json:"disks,omitempty"`
	MemoryFreeBytes  int64    `json:"memory_free_bytes,omitempty"` // what programs can still get
	MemoryTotalBytes int64    `json:"memory_total_bytes,omitempty"`
	Load             *float64 `json:"load,omitempty"` // the last minute's load average
	CPUs             int      `json:"cpus,omitempty"`
}

// Disk is a file system's room.
type Disk struct {
	Path       string `json:"path"`
	FreeBytes  int64  `json:"free_bytes"`
	TotalBytes int64  `json:"total_bytes"`
}

// Values of State.PowerSource.
const (
	PowerBattery = "battery"
	PowerAC      = "ac"
	PowerUPS     = "ups"
	PowerUnknown = "unknown"
)

// Values of State.KeepAwake.
const (
	KeepAwakeOn                = "on"
	KeepAwakeOffUser           = "off_user"
	KeepAwakeOffLowBattery     = "off_low_battery"
	KeepAwakeOffTooHot         = "off_too_hot"
	KeepAwakeOffHelperUnusable = "off_helper_unavailable"
)

// Values of Goodbye.Reason.
const (
	ReasonLowBattery       = "low_battery"
	ReasonTooHot           = "too_hot"
	ReasonUserQuit         = "user_quit"
	ReasonSystemSleep      = "system_sleep"
	ReasonSystemShutdown   = "system_shutdown"
	ReasonUserDisconnected = "user_disconnected"
	// ReasonUpdating: the machine's program restarts for an update and is back within seconds. It still answers the
	// calls it has, and takes no new ones on this connection.
	ReasonUpdating = "updating"
)

// Values of Cancel.Reason.
const (
	CancelDeadline        = "deadline"
	CancelClientCancelled = "client_cancelled"
)

// Values of Notice.Kind.
const (
	NoticeAccountRecovered = "account_recovered"
	// NoticeClientAuthorized: a Claude client was given access; Client names it.
	NoticeClientAuthorized = "client_authorized"
	// NoticeCommandFinished: a long command on a server ended; Machine and Command say which (FR-1037).
	NoticeCommandFinished = "command_finished"
)

// Challenge is the relay's first message.
type Challenge struct {
	Nonce      string    `json:"nonce"`
	ServerTime time.Time `json:"server_time"`
}

// Hello is the agent's answer to the challenge.
type Hello struct {
	DeviceID   string      `json:"device_id"`
	Signature  string      `json:"signature"`
	AppVersion string      `json:"app_version"`
	OSVersion  string      `json:"os_version"`
	Tools      []*mcp.Tool `json:"tools"`
	// FileTools is only on the wire: Encode and Decode keep the file tools in Tools (splitTools).
	FileTools []*mcp.Tool `json:"file_tools,omitempty"`
	State     State       `json:"state"`
	// Features names the later additions to the protocol the agent understands; unknown names
	// are ignored.
	Features []string `json:"features,omitempty"`
	// Kind is KindMac (also when empty) or KindLinux (spec 010).
	Kind string `json:"kind,omitempty"`
	// Name is the name the machine asks to be shown by; empty keeps the one it has (spec 010).
	Name string `json:"name,omitempty"`
	// LeftOut is what Decode took out of Tools because it broke a rule (SoundTools).
	LeftOut []LeftOutTool `json:"-"`
}

// Has reports whether the agent announced the feature.
func (h *Hello) Has(feature string) bool { return slices.Contains(h.Features, feature) }

// MachineKind is the hello's kind, KindMac when it named none.
func (h *Hello) MachineKind() string {
	if h.Kind == "" {
		return KindMac
	}
	return h.Kind
}

// Welcome accepts the agent.
type Welcome struct {
	HeartbeatIntervalS int       `json:"heartbeat_interval_s"`
	ServerTime         time.Time `json:"server_time"`
	// Name is the name the relay kept for the machine, sent when the hello asked for one (spec
	// 010 FR-1002).
	Name string `json:"name,omitempty"`
	// ReportsBlocked: this relay's operator added the block on forwarding problem reports (spec
	// 014 FR-1415a).
	ReportsBlocked bool `json:"reports_blocked,omitempty"`
	// TellsFinished: this relay takes command_finished from a Linux server and tells the owner's Macs.
	TellsFinished bool `json:"tells_finished,omitempty"`
}

// StateUpdate is the heartbeat and change report.
type StateUpdate struct {
	State State `json:"state"`
}

// ToolsUpdate replaces the agent's tool list.
type ToolsUpdate struct {
	Tools     []*mcp.Tool   `json:"tools"`
	FileTools []*mcp.Tool   `json:"file_tools,omitempty"` // as Hello's
	LeftOut   []LeftOutTool `json:"-"`                    // as Hello's
}

// Progress reports progress on a long call.
type Progress struct {
	ID       string   `json:"id"`
	Progress float64  `json:"progress"`
	Total    *float64 `json:"total,omitempty"`
	Message  string   `json:"message,omitempty"`
}

// Result finishes a call. Content is an MCP content array, passed through unchanged.
type Result struct {
	ID                string          `json:"id"`
	Content           json.RawMessage `json:"content"`
	StructuredContent json.RawMessage `json:"structured_content,omitempty"`
	IsError           bool            `json:"is_error"`
	// File is the file a files_get offers; nil in every other result.
	File *File `json:"file,omitempty"`
	// Trouble says that something seems wrong though the call succeeded, for problem reports (FR-1470);
	// the AI reads it in the content. TroubleNothingChanged is the only one.
	Trouble string `json:"trouble,omitempty"`
	// Task is the task the call became, or the one a task tool was asked about; nil in every other result.
	Task *Task `json:"task,omitempty"`
}

// TroubleNothingChanged: the page was the same after a click.
const TroubleNothingChanged = "nothing_changed"

// Goodbye precedes an intentional disconnect.
type Goodbye struct {
	Reason string `json:"reason"`
	State  State  `json:"state"`
}

// WrapUp says that the relay is about to restart: a call that only waits for a command or a page's script is answered now,
// as when its wait is over, and the work goes on. Any other call goes on too, for the seconds the relay has.
type WrapUp struct{}

// Call asks the agent to run a tool.
type Call struct {
	ID         string          `json:"id"`
	Tool       string          `json:"tool"`
	Arguments  json.RawMessage `json:"arguments"`
	DeadlineMS int64           `json:"deadline_ms"`
	// Client is the Claude app that made the call, as the relay's audit names it (FR-637);
	// empty when unknown.
	Client string `json:"client,omitempty"`
	// Origin is what else the relay knows of where the call came from (FR-637a, FR-637b); nil
	// when nothing.
	Origin *Origin `json:"origin,omitempty"`
	// Put is the relay's part of a files_put; nil in every other call.
	Put *Put `json:"put,omitempty"`
	// Task says that the app can take a task instead of the result (FeatureTasks).
	Task bool `json:"task,omitempty"`
}

// Origin is where a call came from, beyond the Claude app's name: what Claude and its app say of
// themselves, cleaned and bounded by the relay, none of it proven. It is for the Owner's own
// record of who did what; nothing decides anything by it.
type Origin struct {
	// Caller is Claude's own words for who is calling: the app, the computer, the task.
	Caller string `json:"caller,omitempty"`
	// Chat is the same for every call of one chat, as far as the app tells chats apart: 8 hex
	// digits of a hash, never the app's own id.
	Chat string `json:"chat,omitempty"`
	// ToolUse is Claude Code's id of the call, which its transcript on the computer it ran on
	// holds too.
	ToolUse string `json:"tool_use,omitempty"`
	// Version and UserAgent are the app's version and the User-Agent of its request.
	Version   string `json:"client_version,omitempty"`
	UserAgent string `json:"user_agent,omitempty"`
	// MetaKeys are the names, not the values, of what the app put in the call's `_meta`.
	MetaKeys []string `json:"meta_keys,omitempty"`
}

// Cancel withdraws a call.
type Cancel struct {
	ID     string `json:"id"`
	Reason string `json:"reason"`
}

// Notice tells the Owner something on the Mac.
type Notice struct {
	Kind   string    `json:"kind"`
	At     time.Time `json:"at"`
	Client string    `json:"client,omitempty"`
	// For NoticeCommandFinished: the server's name, and what it said of the command.
	Machine string           `json:"machine,omitempty"`
	Command *CommandFinished `json:"command,omitempty"`
}

// LongCommand is how long a command must have run for its end to be told to the owner (FR-340).
const LongCommand = 5 * time.Minute

// maxCommandShown is how many characters of a command its end is told with.
const maxCommandShown = 200

// CommandFinished says that a long command ended by itself. The relay passes it on and keeps nothing of it.
type CommandFinished struct {
	Command string `json:"command"` // its first line, at most 200 characters
	Seconds int    `json:"seconds"` // how long it ran
	Exit    int    `json:"exit"`    // its exit status
}

// Finished is the message for a command that ran for d.
func Finished(command string, d time.Duration, exit int) *CommandFinished {
	line, more, _ := strings.Cut(strings.TrimSpace(command), "\n")
	short := []rune(strings.ToValidUTF8(line, "?"))
	if len(short) >= maxCommandShown {
		short, more = short[:maxCommandShown-1], "cut"
	}
	line = string(short)
	if more != "" {
		line += "…"
	}
	return &CommandFinished{Command: line, Seconds: int(d.Seconds()), Exit: exit}
}

// MessageType implements Message.
func (*CommandFinished) MessageType() Type { return TypeCommandFinished }

// Client is one app with access: one approval the Owner gave that still has a live token.
type Client struct {
	ID         string     `json:"id"`       // opaque public handle of the grant
	Name       string     `json:"name"`     // as the consent page showed it
	Host       string     `json:"host"`     // the host the relay checked
	Redirect   string     `json:"redirect"` // host the approval went back to, or RedirectThisComputer
	ApprovedAt time.Time  `json:"approved_at"`
	LastUsedAt *time.Time `json:"last_used_at"` // null until first used
}

// Clients is the full list of apps with access; it replaces the previous one.
type Clients struct {
	Clients []Client `json:"clients"`
}

// RevokeClient asks the relay to remove one app's access.
type RevokeClient struct {
	ID string `json:"id"`
}

func (*Clients) MessageType() Type      { return TypeClients }
func (*RevokeClient) MessageType() Type { return TypeRevokeClient }
func (*Challenge) MessageType() Type    { return TypeChallenge }
func (*Hello) MessageType() Type        { return TypeHello }
func (*Welcome) MessageType() Type      { return TypeWelcome }
func (*StateUpdate) MessageType() Type  { return TypeState }
func (*ToolsUpdate) MessageType() Type  { return TypeTools }
func (*Progress) MessageType() Type     { return TypeProgress }
func (*Result) MessageType() Type       { return TypeResult }
func (*Goodbye) MessageType() Type      { return TypeGoodbye }

// MessageType implements Message.
func (*WrapUp) MessageType() Type { return TypeWrapUp }
func (*Call) MessageType() Type   { return TypeCall }
func (*Cancel) MessageType() Type { return TypeCancel }
func (*Notice) MessageType() Type { return TypeNotice }

func newMessage(t Type) Message {
	switch t {
	case TypeChallenge:
		return &Challenge{}
	case TypeHello:
		return &Hello{}
	case TypeWelcome:
		return &Welcome{}
	case TypeState:
		return &StateUpdate{}
	case TypeTools:
		return &ToolsUpdate{}
	case TypeProgress:
		return &Progress{}
	case TypeResult:
		return &Result{}
	case TypeGoodbye:
		return &Goodbye{}
	case TypeCall:
		return &Call{}
	case TypeCancel:
		return &Cancel{}
	case TypeNotice:
		return &Notice{}
	case TypeClients:
		return &Clients{}
	case TypeRevokeClient:
		return &RevokeClient{}
	case TypeCommandFinished:
		return &CommandFinished{}
	case TypeWrapUp:
		return &WrapUp{}
	case TypeAuditRequest:
		return &AuditRequest{}
	case TypeAudit:
		return &Audit{}
	case TypeAuditCheckpoint:
		return &AuditCheckpoint{}
	case TypeAuditCheckpointSaved:
		return &AuditCheckpointSaved{}
	case TypeReceived:
		return &Received{}
	case TypeLoginsWanted:
		return &LoginsWanted{}
	case TypeLogins:
		return &Logins{}
	case TypeFeedback:
		return &Feedback{}
	case TypeFeedbackSaved:
		return &FeedbackSaved{}
	}
	return nil
}

// DecodeHelloAuth reads only what proves who sent a hello: the device ID and the signature. The
// relay checks them before it parses anything else in the frame (Decode builds and validates the
// whole tool list), so a stranger can't make it do that work. A frame that isn't JSON or isn't a
// hello is ErrProtocolViolation.
func DecodeHelloAuth(data []byte) (deviceID, signature string, err error) {
	var env struct {
		Type      Type   `json:"type"`
		DeviceID  string `json:"device_id"`
		Signature string `json:"signature"`
	}
	if err := json.Unmarshal(data, &env); err != nil {
		return "", "", fmt.Errorf("%w: %w", ErrProtocolViolation, err)
	}
	switch {
	case newMessage(env.Type) == nil:
		return "", "", fmt.Errorf("%w: unknown message type %q", ErrProtocolViolation, env.Type)
	case env.Type != TypeHello:
		return "", "", fmt.Errorf("%w: expected hello, got %s", ErrProtocolViolation, env.Type)
	}
	return env.DeviceID, env.Signature, nil
}

// Decode parses one text frame. Unknown fields are ignored; an unknown or missing type, a
// malformed body, or an oversized tool list is ErrProtocolViolation. A tool that breaks a rule is left
// out of the list and named in LeftOut.
func Decode(data []byte) (Message, error) {
	var env struct {
		Type      Type            `json:"type"`
		Tools     json.RawMessage `json:"tools"`
		FileTools json.RawMessage `json:"file_tools"`
	}
	if err := json.Unmarshal(data, &env); err != nil {
		return nil, fmt.Errorf("%w: %w", ErrProtocolViolation, err)
	}
	msg := newMessage(env.Type)
	if msg == nil {
		return nil, fmt.Errorf("%w: unknown message type %q", ErrProtocolViolation, env.Type)
	}
	if len(env.Tools)+len(env.FileTools) > MaxToolsBytes { // refused before the tools are built in memory
		return nil, fmt.Errorf("%w: tool list larger than %d KiB", ErrProtocolViolation, MaxToolsBytes>>10)
	}
	if err := json.Unmarshal(data, msg); err != nil {
		if env.Type == TypeLogins { // the JSON error can quote a value, and errors are logged
			return nil, fmt.Errorf("%w: logins: malformed", ErrProtocolViolation)
		}
		return nil, fmt.Errorf("%w: %s: %w", ErrProtocolViolation, env.Type, err)
	}
	var err error
	switch m := msg.(type) {
	case *Hello:
		if m.Kind != "" && m.Kind != KindMac && m.Kind != KindLinux {
			return msg, fmt.Errorf("%w: unknown machine kind %q", ErrProtocolViolation, m.Kind)
		}
		m.LeftOut, err = joinTools(&m.Tools, &m.FileTools)
		return msg, err
	case *ToolsUpdate:
		m.LeftOut, err = joinTools(&m.Tools, &m.FileTools)
		return msg, err
	case *Clients:
		return msg, ValidateClients(m.Clients)
	case *RevokeClient:
		if !clientID.MatchString(m.ID) {
			return msg, fmt.Errorf("%w: invalid client id", ErrProtocolViolation)
		}
	case *CommandFinished:
		if m.Command == "" || utf8.RuneCountInString(m.Command) > maxCommandShown || m.Seconds < 0 {
			return msg, fmt.Errorf("%w: command_finished: malformed", ErrProtocolViolation)
		}
	case *AuditRequest:
		return msg, validateAuditRequest(m)
	case *Audit:
		return msg, validateAudit(m)
	case *AuditCheckpoint:
		return msg, validateAuditCheckpoint(m)
	case *AuditCheckpointSaved:
		return msg, validateAuditCheckpointSaved(m)
	case *Received:
		return msg, validateReceived(m)
	case *Logins:
		return msg, validateLogins(m)
	case *Feedback:
		return msg, validateFeedback(m)
	case *FeedbackSaved:
		return msg, validateFeedbackSaved(m)
	}
	return msg, nil
}

var clientID = regexp.MustCompile(`^[A-Za-z0-9_-]{1,64}$`)

// ValidClientID reports whether id has the shape of a clients entry's ID.
func ValidClientID(id string) bool { return clientID.MatchString(id) }

// ValidateClients enforces the contract's rules for a clients list: at most MaxClients entries,
// each with a well-formed, unrepeated ID and a name, host, and redirect.
func ValidateClients(list []Client) error {
	if list == nil {
		return fmt.Errorf("%w: clients must be a list", ErrProtocolViolation)
	}
	if len(list) > MaxClients {
		return fmt.Errorf("%w: more than %d clients", ErrProtocolViolation, MaxClients)
	}
	seen := make(map[string]bool, len(list))
	for _, c := range list {
		switch {
		case !clientID.MatchString(c.ID):
			return fmt.Errorf("%w: invalid client id", ErrProtocolViolation)
		case seen[c.ID]:
			return fmt.Errorf("%w: duplicate client id", ErrProtocolViolation)
		case c.Name == "" || c.Host == "" || c.Redirect == "" || c.ApprovedAt.IsZero():
			return fmt.Errorf("%w: client %q lacks a name, host, redirect, or approval time", ErrProtocolViolation, c.ID)
		}
		seen[c.ID] = true
	}
	return nil
}

// Encode serializes a message with its "type" field first.
func Encode(m Message) ([]byte, error) {
	switch v := m.(type) {
	case *Hello:
		wire := *v
		wire.Tools, wire.FileTools = splitTools(v.Tools)
		m = &wire
	case *ToolsUpdate:
		wire := *v
		wire.Tools, wire.FileTools = splitTools(v.Tools)
		m = &wire
	}
	body, err := json.Marshal(m)
	if err != nil {
		return nil, err
	}
	typ, err := json.Marshal(m.MessageType())
	if err != nil {
		return nil, err
	}
	var buf bytes.Buffer
	buf.WriteString(`{"type":`)
	buf.Write(typ)
	if len(body) > 2 { // body is a JSON object; splice its fields after "type"
		buf.WriteByte(',')
		buf.Write(body[1:])
	} else {
		buf.WriteByte('}')
	}
	return buf.Bytes(), nil
}

var toolName = regexp.MustCompile(`^[A-Za-z0-9_.-]{1,128}$`)

// LeftOutTool is a tool that broke a rule: its name, as the machine sent it, and why.
type LeftOutTool struct {
	Name string
	Why  error
}

// SoundTools divides a machine's tools by the contract's rules for each: a valid name nothing else has
// (of two the first stays) and the relay doesn't use, object input (and output) schemas, no property of
// the relay's, and nothing else the MCP SDK's AddTool refuses (it panics, for example on an invalid
// x-mcp-header annotation), so a machine can't make the relay panic. Only the tools that break a rule are
// left out: one wrong tool must not take the machine offline (FR-091a).
func SoundTools(tools []*mcp.Tool) (sound []*mcp.Tool, leftOut []LeftOutTool) {
	seen := make(map[string]bool, len(tools))
	trial := mcp.NewServer(&mcp.Implementation{Name: "validate", Version: "0"}, nil)
	for _, t := range tools {
		if t == nil {
			leftOut = append(leftOut, LeftOutTool{Why: errors.New("not a tool")})
			continue
		}
		why := checkTool(t)
		if why == nil && seen[t.Name] {
			why = errors.New("another tool has this name")
		}
		if why == nil {
			why = TryAddTool(trial, t, refuseCalls)
		}
		if why != nil {
			leftOut = append(leftOut, LeftOutTool{Name: t.Name, Why: why})
			continue
		}
		seen[t.Name] = true
		sound = append(sound, t)
	}
	return sound, leftOut
}

// checkTool is the rules a tool keeps or breaks by itself.
func checkTool(t *mcp.Tool) error {
	switch {
	case !toolName.MatchString(t.Name):
		return errors.New("invalid name")
	case t.Name == RelayToolLaptopStatus || t.Name == RelayToolMachines || t.Name == RelayToolFeedback || t.Name == ReportPartTool || t.Name == TransferTool ||
		t.Name == TaskGetTool || t.Name == TaskCancelTool:
		return errors.New("the name is reserved by the relay")
	case !isObjectSchema(t.InputSchema):
		return errors.New(`inputSchema must have type "object"`)
	case t.OutputSchema != nil && !isObjectSchema(t.OutputSchema):
		return errors.New(`outputSchema must have type "object"`)
	}
	for _, relays := range []string{MachineArgument, CallerArgument} {
		if defines(t.InputSchema, relays) {
			return fmt.Errorf("the input property %q is the relay's", relays)
		}
	}
	return nil
}

// TryAddTool adds t to srv, turning the SDK's panic on a tool it refuses into an error. It checks
// exactly what the pinned SDK checks, so the rules can't drift from it.
func TryAddTool(srv *mcp.Server, t *mcp.Tool, h mcp.ToolHandler) (err error) {
	defer func() {
		if p := recover(); p != nil {
			err = fmt.Errorf("refused by the MCP SDK: %v", p)
		}
	}()
	srv.AddTool(t, h)
	return nil
}

func refuseCalls(context.Context, *mcp.CallToolRequest) (*mcp.CallToolResult, error) {
	return nil, errors.New("validation only")
}

func defines(schema any, property string) bool {
	m, _ := schema.(map[string]any)
	props, _ := m["properties"].(map[string]any)
	_, ok := props[property]
	return ok
}

func isObjectSchema(schema any) bool {
	m, ok := schema.(map[string]any)
	return ok && m["type"] == "object"
}
