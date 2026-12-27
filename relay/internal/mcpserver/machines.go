package mcpserver

import (
	"context"
	"encoding/json"
	"fmt"
	"reflect"
	"slices"
	"strings"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/store"
)

// Several machines behind one connector (spec 010): the tool list is the union
// of the machines' tools, one copy per name with a machine argument; each call is routed to the
// machine it names, or to the only one that can run it.

// machine is one paired machine as the relay knows it.
type machine struct {
	Device        store.Device
	Online        bool
	Rejoining     bool // not connected yet after the relay's start, but about to be (FR-014b)
	LastSeen      time.Time
	OfflineReason string
	State         *agentproto.State // last reported; nil if never reported
	Tools         []*mcp.Tool       // last reported list
}

func (m machine) tool(name string) *mcp.Tool {
	for _, t := range m.Tools {
		if t.Name == name {
			return t
		}
	}
	return nil
}

// machines reads the Owner's paired machines, oldest pairing first.
func (s *Server) machines(ctx context.Context, userID string) []machine {
	devices, err := s.store.ActiveDevices(ctx, userID)
	if err != nil {
		return nil
	}
	out := make([]machine, 0, len(devices))
	for _, d := range devices {
		m := machine{Device: d, Online: s.hub.Online(d.ID)}
		if st, err := s.store.DeviceState(ctx, d.ID); err == nil {
			m.LastSeen, m.OfflineReason = st.LastSeenAt, st.OfflineReason
			m.Rejoining = !m.Online && s.hub.Rejoining(st)
			if st.StateJSON != nil {
				var state agentproto.State
				if json.Unmarshal(st.StateJSON, &state) == nil {
					m.State = &state
				}
			}
			if st.ToolsJSON != nil {
				var tools []*mcp.Tool
				if err := json.Unmarshal(st.ToolsJSON, &tools); err != nil {
					s.opts.Logger.Error("stored tools unreadable", "device", d.ID, "err", err)
				} else { // checked on arrival too, maybe by an older relay; never hand the SDK a tool it would panic on
					m.Tools, _ = agentproto.SoundTools(tools)
				}
			}
		}
		out = append(out, m)
	}
	return out
}

// kindOrder puts Macs before Linux servers in merged descriptions.
var kindOrder = []string{store.KindMac, store.KindLinux}

const machineArgDescription = "The machine to use, by name, as the machines tool lists it. Leave it out when only one machine offers this tool."

// machinesTool is the relay's own list of the Owner's machines (FR-1006).
var machinesTool = &mcp.Tool{
	Name:  agentproto.RelayToolMachines,
	Title: "Your Machines",
	Description: "Lists the machines you can reach through Latchkey: each one's name, whether it's a Mac or a Linux server, " +
		"whether it's online (or when it was last seen), and the tools it offers. Call it when you don't know which machine to use; " +
		"then pass the name as machine to the other tools.",
	InputSchema: map[string]any{"type": "object", "properties": map[string]any{}, "additionalProperties": false},
	Annotations: &mcp.ToolAnnotations{ReadOnlyHint: true, OpenWorldHint: ptr(false)},
}

func ptr[T any](v T) *T { return &v }

// mergedTools is what Claude sees: the machines tool (while any machine is paired) and one tool
// per name any machine offers, with descriptions per kind of machine and the machine
// and caller arguments.
func mergedTools(ms []machine, sharing bool) []*mcp.Tool {
	if len(ms) == 0 {
		return nil
	}
	var names []string
	for _, m := range ms {
		for _, t := range m.Tools {
			if !slices.Contains(names, t.Name) {
				names = append(names, t.Name)
			}
		}
	}
	slices.Sort(names)
	out := []*mcp.Tool{withCaller(machinesTool)}
	if sharing { // spec 014 FR-1401: no tool while the Owner doesn't share
		out = append(out, withCaller(feedbackTool))
	}
	for _, name := range names {
		out = append(out, mergeTool(name, ms))
	}
	return out
}

// mergeTool builds one tool from the definitions the machines give for name: per kind, the
// definition of that kind's most recently seen machine.
func mergeTool(name string, ms []machine) *mcp.Tool {
	type def struct {
		kind string
		tool *mcp.Tool
		seen time.Time
	}
	var defs []def
	for _, kind := range kindOrder {
		var best *def
		for _, m := range ms {
			t := m.tool(name)
			if t == nil || m.Device.Kind != kind {
				continue
			}
			if best == nil || m.LastSeen.After(best.seen) {
				best = &def{kind, t, m.LastSeen}
			}
		}
		if best != nil {
			defs = append(defs, *best)
		}
	}
	merged := copyTool(defs[0].tool)
	if len(defs) > 1 {
		var parts []string
		for _, d := range defs {
			parts = append(parts, "On a "+kindPhrase(d.kind)+": "+d.tool.Description)
		}
		merged.Description = strings.Join(parts, "\n\n")
		schemas := make([]map[string]any, len(defs))
		kinds := make([]string, len(defs))
		for i, d := range defs {
			schemas[i], _ = toMap(d.tool.InputSchema)
			kinds[i] = d.kind
		}
		merged.InputSchema = unionSchema(schemas, kinds)
		merged.Annotations = unionAnnotations(defs[0].tool.Annotations, defs[1].tool.Annotations)
		if !reflect.DeepEqual(defs[0].tool.OutputSchema, defs[1].tool.OutputSchema) {
			merged.OutputSchema = nil
		}
		deadline := time.Duration(0)
		for _, d := range defs {
			deadline = max(deadline, agentproto.ToolDeadline(d.tool))
		}
		if merged.Meta == nil {
			merged.Meta = mcp.Meta{}
		}
		merged.Meta[agentproto.DeadlineMetaKey] = float64(deadline.Milliseconds())
	}
	schema, _ := toMap(merged.InputSchema)
	if schema == nil {
		schema = map[string]any{"type": "object"}
	}
	props, _ := schema["properties"].(map[string]any)
	if props == nil {
		props = map[string]any{}
	}
	props[agentproto.MachineArgument] = map[string]any{"type": "string", "description": machineArgDescription}
	schema["properties"] = props
	addCaller(schema)
	merged.InputSchema = schema
	return merged
}

func kindPhrase(kind string) string {
	if kind == store.KindLinux {
		return "Linux server"
	}
	return "Mac"
}

// onlyPhrase says that only machines of this kind have something: "Mac only", "Linux servers
// only".
func onlyPhrase(kind string) string {
	if kind == store.KindLinux {
		return "Linux servers only"
	}
	return kindPhrase(kind) + " only"
}

func copyTool(t *mcp.Tool) *mcp.Tool {
	data, err := json.Marshal(t)
	if err != nil {
		return t
	}
	var out mcp.Tool
	if json.Unmarshal(data, &out) != nil {
		return t
	}
	return &out
}

func toMap(v any) (map[string]any, bool) {
	data, err := json.Marshal(v)
	if err != nil {
		return nil, false
	}
	var m map[string]any
	if json.Unmarshal(data, &m) != nil {
		return nil, false
	}
	return m, true
}

// unionSchema unites object schemas: every property of any of them (the first definition wins,
// enum values are united), a property some kinds lack marked "(Mac only)" or "(Linux servers
// only)", enum values some kinds lack named the same way in the property's description (decided
// 2026-11-24: a Mac refused latchkey_log's "settings", which only Linux servers have), and
// required only what all require.
func unionSchema(schemas []map[string]any, kinds []string) map[string]any {
	out := map[string]any{"type": "object"}
	props := map[string]any{}
	has := map[string][]string{}
	enumKinds := map[string][]string{}          // property → the kinds whose schema has an enum for it
	valueKinds := map[string]map[any][]string{} // property → enum value → the kinds that take it
	var order []string
	for i, s := range schemas {
		p, _ := s["properties"].(map[string]any)
		keys := make([]string, 0, len(p))
		for k := range p {
			keys = append(keys, k)
		}
		slices.Sort(keys)
		for _, k := range keys {
			has[k] = append(has[k], kinds[i])
			prop, _ := p[k].(map[string]any)
			if vals, ok := prop["enum"].([]any); ok {
				enumKinds[k] = append(enumKinds[k], kinds[i])
				if valueKinds[k] == nil {
					valueKinds[k] = map[any][]string{}
				}
				for _, v := range vals {
					valueKinds[k][v] = append(valueKinds[k][v], kinds[i])
				}
			}
			old, seen := props[k].(map[string]any)
			if !seen {
				props[k] = prop
				order = append(order, k)
				continue
			}
			if a, ok := old["enum"].([]any); ok {
				if b, ok := prop["enum"].([]any); ok {
					for _, v := range b {
						if !slices.Contains(a, v) {
							a = append(a, v)
						}
					}
					old["enum"] = a
				}
			}
		}
	}
	for _, k := range order {
		if len(enumKinds[k]) > 1 {
			prop, _ := props[k].(map[string]any)
			vals, _ := prop["enum"].([]any)
			var notes []string
			for _, v := range vals {
				if ks := valueKinds[k][v]; len(ks) < len(enumKinds[k]) {
					notes = append(notes, fmt.Sprint(v)+": "+onlyPhrase(ks[0]))
				}
			}
			if len(notes) > 0 {
				desc, _ := prop["description"].(string)
				prop["description"] = strings.TrimSpace(desc + " (" + strings.Join(notes, "; ") + ")")
			}
		}
		if len(has[k]) < len(kinds) {
			prop, _ := props[k].(map[string]any)
			if prop == nil {
				prop = map[string]any{}
			}
			desc, _ := prop["description"].(string)
			prop["description"] = strings.TrimSpace(desc + " (" + onlyPhrase(has[k][0]) + ")")
			props[k] = prop
		}
	}
	out["properties"] = props
	var required []any
	if first, ok := schemas[0]["required"].([]any); ok {
		for _, r := range first {
			all := true
			for _, s := range schemas[1:] {
				if req, _ := s["required"].([]any); !slices.Contains(req, r) {
					all = false
				}
			}
			if all {
				required = append(required, r)
			}
		}
	}
	if len(required) > 0 {
		out["required"] = required
	}
	return out
}

// unionAnnotations: read-only and idempotent only if both are; destructive and open-world if
// either is (or doesn't say, which MCP reads as yes).
func unionAnnotations(a, b *mcp.ToolAnnotations) *mcp.ToolAnnotations {
	if a == nil || b == nil {
		return nil
	}
	yes := func(p *bool) bool { return p == nil || *p }
	return &mcp.ToolAnnotations{
		ReadOnlyHint:    a.ReadOnlyHint && b.ReadOnlyHint,
		IdempotentHint:  a.IdempotentHint && b.IdempotentHint,
		DestructiveHint: ptr(yes(a.DestructiveHint) || yes(b.DestructiveHint)),
		OpenWorldHint:   ptr(yes(a.OpenWorldHint) || yes(b.OpenWorldHint)),
		Title:           a.Title,
	}
}

// takeRelayArguments removes the arguments that are the relay's (the machine, which it returns,
// and the caller) from a call's arguments.
func takeRelayArguments(args json.RawMessage) (name string, rest json.RawMessage) {
	var m map[string]json.RawMessage
	if len(args) == 0 || json.Unmarshal(args, &m) != nil {
		return "", args
	}
	raw, named := m[agentproto.MachineArgument]
	_, called := m[agentproto.CallerArgument]
	if !named && !called {
		return "", args
	}
	_ = json.Unmarshal(raw, &name)
	delete(m, agentproto.MachineArgument)
	delete(m, agentproto.CallerArgument)
	rest, err := json.Marshal(m)
	if err != nil {
		return name, args
	}
	return strings.TrimSpace(name), rest
}

// choose picks the machine for a call of tool. It returns the machine, or the text
// that answers the call instead.
func choose(ms []machine, tool, named string, now time.Time) (machine, string) {
	var offering []machine
	for _, m := range ms {
		if m.tool(tool) != nil {
			offering = append(offering, m)
		}
	}
	if named != "" {
		for _, m := range ms {
			if store.NameKey(m.Device.Name) != store.NameKey(named) {
				continue
			}
			if m.tool(tool) == nil {
				if len(offering) == 0 {
					return machine{}, fmt.Sprintf("No machine offers %s.", tool)
				}
				return machine{}, fmt.Sprintf("%s doesn't offer %s. It's offered by: %s.", m.Device.Name, tool, list(offering, now))
			}
			return m, ""
		}
		return machine{}, fmt.Sprintf("No machine is called %q. Your machines: %s.", named, list(ms, now))
	}
	switch {
	case len(offering) == 0:
		return machine{}, fmt.Sprintf("No machine offers %s.", tool)
	case len(offering) == 1:
		return offering[0], ""
	}
	var online []machine
	for _, m := range offering {
		if m.Online || m.Rejoining { // never another machine only because it reconnected first
			online = append(online, m)
		}
	}
	if len(online) == 1 {
		return online[0], ""
	}
	return machine{}, fmt.Sprintf("Several machines offer %s: %s. Name one with machine.", tool, list(offering, now))
}

// list names machines with their kind and whether they're online.
func list(ms []machine, now time.Time) string {
	parts := make([]string, len(ms))
	for i, m := range ms {
		parts[i] = fmt.Sprintf("%s (%s, %s)", m.Device.Name, kindWord(m.Device.Kind), onlineWord(m, now))
	}
	return strings.Join(parts, ", ")
}

// machinesResult answers the machines tool, as text only: with structured content present,
// Claude's apps show that instead of the text (live check 2026-10-22, .claude/rules/macos.md).
func machinesResult(ms []machine, now time.Time) *mcp.CallToolResult {
	var b strings.Builder
	if len(ms) == 1 {
		b.WriteString("Your machine:\n")
	} else {
		fmt.Fprintf(&b, "Your machines (%d):\n", len(ms))
	}
	for _, m := range ms {
		var tools []string
		for _, t := range m.Tools {
			tools = append(tools, t.Name)
		}
		fmt.Fprintf(&b, "- %s · %s", m.Device.Name, kindPhrase(m.Device.Kind))
		var about []string
		if m.Device.AppVersion != "" {
			about = append(about, "Latchkey "+m.Device.AppVersion)
		}
		if m.Device.OSVersion != "" {
			if m.Device.Kind == store.KindMac {
				about = append(about, "macOS "+m.Device.OSVersion)
			} else {
				about = append(about, m.Device.OSVersion)
			}
		}
		if len(about) > 0 {
			fmt.Fprintf(&b, " (%s)", strings.Join(about, ", "))
		}
		if m.Online {
			line := statusLine(m.Device.Name, m.Device.Kind, m.State)
			b.WriteString(" · " + strings.TrimPrefix(line, fmt.Sprintf("%s (%s): ", m.Device.Name, kindWord(m.Device.Kind))))
		} else {
			b.WriteString(" · " + onlineWord(m, now))
		}
		if len(tools) == 0 {
			b.WriteString(" · offers no tools (all turned off on it)\n")
		} else {
			b.WriteString(" · offers: " + strings.Join(tools, ", ") + "\n")
		}
	}
	if len(ms) > 1 {
		b.WriteString("Pass a machine's name as machine when more than one offers a tool.\n")
	}
	// A chat keeps the tool list it read; this one is always fresh (problem report of 2026-12-26:
	// Claude told the owner a tool didn't exist).
	b.WriteString("If a tool offered here isn't among yours, it was turned on after this chat read its tools: a new chat has it.")
	return &mcp.CallToolResult{Content: []mcp.Content{&mcp.TextContent{Text: strings.TrimRight(b.String(), "\n")}}}
}

// instructions is what the relay tells Claude's apps at initialize (plan "How Claude uses it");
// every rule in it is in the tool descriptions too, since not every app shows it to Claude.
const instructions = "Latchkey reaches the owner's own machines: Macs and Linux servers. " +
	"The machines tool lists them, whether each is online, and what each offers. " +
	"When more than one machine offers a tool, pass the machine's name as machine; when only one does, leave it out. " +
	"Every answer ends with the answering machine's state and the other machines."

// signInTool is the tool that makes signInInstructions true.
const signInTool = "logins_fill"

// signInInstructions follows instructions only while a machine of the Owner's offers signInTool
// (Constitution III). Claude Code shows Claude only tool names and the instructions until it looks
// a tool up, so without this Claude can meet a sign-in page not knowing Latchkey can help (FR-1381).
const signInInstructions = " Latchkey can also sign in to websites, with any passwords the owner saved in it for you to use: " +
	"when a page asks for a sign-in, logins_find lists the saved ones and logins_fill fills one in, without showing you the password."

// tellTools adds the sign-in guidance to what a new connection is told, by the tools offered then.
func (u *userServer) tellTools(next mcp.MethodHandler) mcp.MethodHandler {
	add := func(instructions string) string {
		if u.offers(signInTool) {
			instructions += signInInstructions
		}
		return instructions
	}
	return func(ctx context.Context, method string, req mcp.Request) (mcp.Result, error) {
		res, err := next(ctx, method, req)
		if err != nil {
			return res, err
		}
		switch r := res.(type) {
		case *mcp.InitializeResult:
			r.Instructions = add(r.Instructions)
		case *mcp.DiscoverResult: // clients of 2026-07-28 and later, which never initialize
			r.Instructions = add(r.Instructions)
		}
		return res, nil
	}
}

func (u *userServer) offers(tool string) bool {
	u.mu.Lock()
	defer u.mu.Unlock()
	_, ok := u.tools[tool]
	return ok
}
