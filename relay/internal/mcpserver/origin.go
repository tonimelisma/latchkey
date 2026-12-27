package mcpserver

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// callerArgDescription is in every tool Claude sees, so it is short. It asks which app because
// nothing else tells them apart: Claude Duet, a chat and Claude Code can all give one app name.
const callerArgDescription = "Who is calling, for the owner's activity log: which AI app you are, by its own full name (say if it's a web chat or a coding app), " +
	"the computer you run on if you already know it, and the task in a few words, like \"<app> on Work Mac: fix login page\". " +
	"The same in every call of a chat."

// Bounds of what a client says of itself.
const (
	maxToolUse   = 128
	maxUserAgent = 200
	maxVersion   = 64
	maxMetaKeys  = 16
	maxMetaKey   = 64
)

// claudeCodeToolUseKey is the `_meta` key in which Claude Code gives its own id of the call, the
// one its transcript holds (measured 2026-11-29; undocumented).
const claudeCodeToolUseKey = "claudecode/toolUseId"

// addCaller adds the caller argument to a tool's input schema, as required: Claude then gives it
// in every call. The relay doesn't insist on it, so a chat with an older tool list still works.
func addCaller(schema map[string]any) {
	props, _ := schema["properties"].(map[string]any)
	if props == nil {
		props = map[string]any{}
	}
	props[agentproto.CallerArgument] = map[string]any{"type": "string", "description": callerArgDescription}
	schema["properties"] = props
	required, _ := schema["required"].([]any)
	schema["required"] = append(slices.Clone(required), agentproto.CallerArgument)
}

// withCaller is one of the relay's own tools with the caller argument.
func withCaller(t *mcp.Tool) *mcp.Tool {
	out := copyTool(t)
	schema, _ := toMap(out.InputSchema)
	addCaller(schema)
	out.InputSchema = schema
	return out
}

// originOf is what a call says of where it came from, beyond the app's name (FR-637a, FR-637b);
// nil when it says nothing.
func originOf(req *mcp.CallToolRequest) *agentproto.Origin {
	if req == nil {
		return nil
	}
	var o agentproto.Origin
	if s := sessionOf(req); s != "" {
		sum := sha256.Sum256([]byte(s))
		o.Chat = hex.EncodeToString(sum[:4])
	}
	if info := req.ClientInfo(); info != nil {
		o.Version = cleanText(info.Version, maxVersion)
	}
	if req.Extra != nil {
		o.UserAgent = cleanText(req.Extra.Header.Get("User-Agent"), maxUserAgent)
	}
	if req.Params != nil {
		var args struct {
			Caller any `json:"caller"` // any: a caller that isn't text is no reason to lose the rest
		}
		_ = json.Unmarshal(req.Params.Arguments, &args)
		if s, ok := args.Caller.(string); ok {
			o.Caller = cleanText(strings.TrimSpace(s), agentproto.MaxCaller)
		}
		if s, ok := req.Params.Meta[claudeCodeToolUseKey].(string); ok {
			o.ToolUse = cleanText(s, maxToolUse)
		}
		for k := range req.Params.Meta {
			o.MetaKeys = append(o.MetaKeys, cleanText(k, maxMetaKey))
		}
		slices.Sort(o.MetaKeys)
		o.MetaKeys = o.MetaKeys[:min(len(o.MetaKeys), maxMetaKeys)]
	}
	if o.Caller == "" && o.Chat == "" && o.ToolUse == "" && o.Version == "" && o.UserAgent == "" && len(o.MetaKeys) == 0 {
		return nil
	}
	return &o
}

// withoutCaller is a call's arguments without the caller, for a problem report (FR-637c).
func withoutCaller(args json.RawMessage) json.RawMessage {
	var m map[string]json.RawMessage
	if json.Unmarshal(args, &m) != nil {
		return args
	}
	if _, ok := m[agentproto.CallerArgument]; !ok {
		return args
	}
	delete(m, agentproto.CallerArgument)
	rest, err := json.Marshal(m)
	if err != nil {
		return nil
	}
	return rest
}

// cleanText makes text a client chose safe to store and show: no control or formatting characters
// (newlines, escapes, direction overrides), at most limit characters.
func cleanText(s string, limit int) string {
	var b strings.Builder
	n := 0
	for _, r := range s {
		if n == limit {
			break
		}
		if unicode.IsControl(r) || unicode.Is(unicode.Cf, r) || r == utf8.RuneError {
			continue
		}
		b.WriteRune(r)
		n++
	}
	return b.String()
}
