// Package tools is what the Linux program's tools have in common: their MCP definitions, their
// arguments, and their results (text, or an image; structured content only for the relay, which
// keeps it: Claude's apps would show that instead of the text).
package tools

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"math"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// Content is one MCP content block.
type Content map[string]any

// Result is a tool's answer.
type Result struct {
	Content []Content
	IsError bool
	// File is the file files_get offers; the relay turns it into an address.
	File *agentproto.File
	// Refusal is why a transfer the relay asked for was refused (agentproto.TransferRefusal).
	Refusal string
	// Trouble says that something seems wrong though the call succeeded (agentproto.Result.Trouble).
	Trouble string
	// Goes is the work that goes on after this answer; nil when none does.
	Goes *Ongoing
	// Task is the task the relay is told of (agentproto.Result.Task).
	Task *agentproto.Task
}

// Ongoing is work that outlasts the call that began it: a command, or a script in a page. An app that
// takes tasks gets one instead of the answer that says so (ADR 0280).
type Ongoing struct {
	// About says, for whoever follows the task, how the work can be used meanwhile.
	About string
	// Now says how far the work is, each time somebody asks about the task; nil when that isn't known.
	Now func() string
	// Left says what of the work is there also when a stop of Latchkey cuts it off, or "".
	Left string
	// Done closes when there is a result.
	Done <-chan struct{}
	// Result is what the call would have answered had it waited; called once, after Done.
	Result func() Result
	// Stop asks the work to end. It may still end by itself.
	Stop func()
	// Asked is called each time somebody asks about the task; nil when that changes nothing.
	Asked func()
	// Ref names the work for the next version of the program, which may take it over in an update; "" when it can't.
	Ref string
	// Untold takes back that the answer told anything, since the app gets the task in its place; may be nil.
	Untold func()
}

// Text answers with text.
func Text(s string) Result { return Result{Content: []Content{{"type": "text", "text": s}}} }

// Failf answers with an error Claude can act on.
func Failf(format string, a ...any) Result {
	r := Text(fmt.Sprintf(format, a...))
	r.IsError = true
	return r
}

// Image answers with a picture Claude sees.
func Image(data []byte, mimeType string) Result {
	return Result{Content: []Content{{"type": "image", "data": base64.StdEncoding.EncodeToString(data), "mimeType": mimeType}}}
}

// Encode turns the result into the protocol's result for a call.
func (r Result) Encode(callID string) *agentproto.Result {
	content, err := json.Marshal(r.Content)
	if err != nil {
		content, _ = json.Marshal([]Content{{"type": "text", "text": "The result couldn't be encoded: " + err.Error()}})
		r.IsError = true
	}
	res := &agentproto.Result{ID: callID, Content: content, IsError: r.IsError, File: r.File, Trouble: r.Trouble, Task: r.Task}
	if r.Refusal != "" {
		res.StructuredContent, _ = json.Marshal(agentproto.TransferRefusal{Code: r.Refusal})
	}
	return res
}

type putKey struct{}

// WithPut gives a tool the relay's own part of a files_put call, which isn't among the arguments:
// the app writes those.
func WithPut(ctx context.Context, p *agentproto.Put) context.Context {
	return context.WithValue(ctx, putKey{}, p)
}

// PutOf is the relay's part of the call, nil when there is none.
func PutOf(ctx context.Context) *agentproto.Put {
	p, _ := ctx.Value(putKey{}).(*agentproto.Put)
	return p
}

type wrapUpKey struct{}

// WithWrapUp gives a tool what closes when a call that only waits should answer now, because the way to its app is
// about to be cut for a moment.
func WithWrapUp(ctx context.Context, wrap <-chan struct{}) context.Context {
	return context.WithValue(ctx, wrapUpKey{}, wrap)
}

// WrapUp closes when a call that only waits for work that goes on should answer now; nil when that never comes.
func WrapUp(ctx context.Context) <-chan struct{} {
	wrap, _ := ctx.Value(wrapUpKey{}).(<-chan struct{})
	return wrap
}

// Tool is one tool: its definition and what runs it.
type Tool struct {
	Def *mcp.Tool
	Run func(ctx context.Context, args Args) Result
}

// Spec describes a tool for Make.
type Spec struct {
	Name, Title, Description string
	Input                    map[string]any // property name → JSON schema
	Required                 []string
	ReadOnly                 bool
	Destructive              bool
	OpenWorld                bool
	DeadlineMS               int // 0: the relay's default
}

// Make builds an MCP tool definition.
func Make(s Spec) *mcp.Tool {
	schema := map[string]any{"type": "object", "properties": s.Input}
	if s.Input == nil {
		schema["properties"] = map[string]any{}
	}
	if len(s.Required) > 0 {
		req := make([]any, len(s.Required))
		for i, r := range s.Required {
			req[i] = r
		}
		schema["required"] = req
	}
	t := &mcp.Tool{
		Name: s.Name, Title: s.Title, Description: s.Description, InputSchema: schema,
		Annotations: &mcp.ToolAnnotations{
			ReadOnlyHint: s.ReadOnly, DestructiveHint: &s.Destructive, OpenWorldHint: &s.OpenWorld,
		},
	}
	if s.DeadlineMS > 0 {
		t.Meta = mcp.Meta{agentproto.DeadlineMetaKey: float64(s.DeadlineMS)}
	}
	return t
}

// String is a string property's schema.
func String(desc string) map[string]any { return map[string]any{"type": "string", "description": desc} }

// Integer is an integer property's schema.
func Integer(desc string) map[string]any {
	return map[string]any{"type": "integer", "description": desc}
}

// Number is a number property's schema.
func Number(desc string) map[string]any {
	return map[string]any{"type": "number", "description": desc}
}

// Bool is a boolean property's schema.
func Bool(desc string) map[string]any { return map[string]any{"type": "boolean", "description": desc} }

// Enum is a string property with fixed values.
func Enum(values []string, desc string) map[string]any {
	vs := make([]any, len(values))
	for i, v := range values {
		vs[i] = v
	}
	return map[string]any{"type": "string", "enum": vs, "description": desc}
}

// List is a list-of-text property's schema.
func List(desc string) map[string]any {
	return map[string]any{"type": "array", "items": map[string]any{"type": "string"}, "description": desc}
}

// Args are a call's arguments.
type Args map[string]any

// ParseArgs reads a call's arguments; none is an empty set.
func ParseArgs(raw json.RawMessage) (Args, error) {
	a := Args{}
	if len(raw) == 0 || string(raw) == "null" {
		return a, nil
	}
	if err := json.Unmarshal(raw, &a); err != nil {
		return nil, fmt.Errorf("the arguments aren't a JSON object: %w", err)
	}
	return a, nil
}

// Has reports whether the argument was given (and isn't null or an empty string).
func (a Args) Has(name string) bool {
	v, ok := a[name]
	if !ok || v == nil {
		return false
	}
	s, isString := v.(string)
	return !isString || s != ""
}

// String is a string argument, "" when missing.
func (a Args) String(name string) (string, error) {
	v, ok := a[name]
	if !ok || v == nil {
		return "", nil
	}
	s, isString := v.(string)
	if !isString {
		return "", fmt.Errorf("%s must be text", name)
	}
	return s, nil
}

// Bool is a boolean argument, def when missing.
func (a Args) Bool(name string, def bool) (bool, error) {
	v, ok := a[name]
	if !ok || v == nil {
		return def, nil
	}
	b, isBool := v.(bool)
	if !isBool {
		return false, fmt.Errorf("%s must be true or false", name)
	}
	return b, nil
}

// Number is a number argument within [lo, hi], def when missing.
func (a Args) Number(name string, def, lo, hi float64) (float64, error) {
	v, ok := a[name]
	if !ok || v == nil {
		return def, nil
	}
	f, isNumber := v.(float64) // what JSON gives
	if n, isInt := v.(int); isInt {
		f, isNumber = float64(n), true
	}
	if !isNumber {
		return 0, fmt.Errorf("%s must be a number", name)
	}
	if !(f >= lo && f <= hi) {
		return 0, fmt.Errorf("%s must be from %g to %g", name, lo, hi)
	}
	return f, nil
}

// Int is a whole-number argument within [lo, hi], def when missing.
func (a Args) Int(name string, def, lo, hi int) (int, error) {
	v, ok := a[name]
	if !ok || v == nil {
		return def, nil
	}
	f, isNumber := v.(float64) // what JSON gives
	if n, isInt := v.(int); isInt {
		f, isNumber = float64(n), true
	}
	if !isNumber || f != math.Trunc(f) {
		return 0, fmt.Errorf("%s must be a whole number", name)
	}
	if f < float64(lo) || f > float64(hi) {
		return 0, fmt.Errorf("%s must be from %d to %d", name, lo, hi)
	}
	return int(f), nil
}

// Texts is a list-of-text argument that may also be one text.
func (a Args) Texts(name string) ([]string, error) {
	if s, isString := a[name].(string); isString {
		return []string{s}, nil
	}
	return a.Strings(name)
}

// Strings is a list-of-text argument.
func (a Args) Strings(name string) ([]string, error) {
	v, ok := a[name]
	if !ok || v == nil {
		return nil, nil
	}
	list, isList := v.([]any)
	if !isList {
		return nil, fmt.Errorf("%s must be a list", name)
	}
	out := make([]string, 0, len(list))
	for _, item := range list {
		s, isString := item.(string)
		if !isString {
			return nil, fmt.Errorf("%s must be a list of text", name)
		}
		out = append(out, s)
	}
	return out, nil
}
