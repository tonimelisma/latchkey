package testagent

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// Files is a pretend machine's files, in memory, for files_get, files_put and the transfers
// behind them: Handler answers as the contract says, without a real machine's rules.
type Files struct {
	Relay *url.URL

	mu     sync.Mutex
	files  map[string][]byte
	staged map[string][]byte
	// Transfers are the arguments of every transfer asked for.
	transfers []agentproto.TransferArgs
	// CutAt ends a send after that many bytes, as a lost connection does; 0: never.
	CutAt int64
	// describing runs before files_get is answered (Describing).
	describing func()
}

// NewFiles returns no files, on a machine paired with the relay at base.
func NewFiles(base string) *Files {
	u, err := url.Parse(base)
	if err != nil {
		panic(err)
	}
	return &Files{Relay: u, files: map[string][]byte{}, staged: map[string][]byte{}}
}

// Tools are the two tools.
func (f *Files) Tools() []*mcp.Tool {
	object := func(props map[string]any, required ...any) map[string]any {
		return map[string]any{"type": "object", "properties": props, "required": required}
	}
	text := map[string]any{"type": "string"}
	file := object(map[string]any{
		"id": text, "name": text, "mimeType": text, "size": map[string]any{"type": "integer"},
		"digest": object(map[string]any{"algorithm": text, "value": text}, "algorithm", "value"),
	}, "id", "mimeType", "size", "digest")
	file["x-mcp-file"] = map[string]any{"maxSize": float64(agentproto.MaxTransferBytes)}
	return []*mcp.Tool{
		{Name: agentproto.ToolFilesGet, InputSchema: object(map[string]any{"path": text}, "path")},
		{Name: agentproto.ToolFilesPut, InputSchema: object(map[string]any{
			"file": file, "path": text, "overwrite": map[string]any{"type": "boolean"},
		}, "file", "path")},
	}
}

// Set gives the file at path these bytes.
func (f *Files) Set(path string, b []byte) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.files[path] = b
}

// Describing has f run each time files_get is asked, before its answer.
func (f *Files) Describing(run func()) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.describing = run
}

// Get is the bytes of the file at path.
func (f *Files) Get(path string) ([]byte, bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	b, ok := f.files[path]
	return b, ok
}

// Transfers are the transfers asked for so far.
func (f *Files) Transfers() []agentproto.TransferArgs {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]agentproto.TransferArgs(nil), f.transfers...)
}

func sum(b []byte) string {
	s := sha256.Sum256(b)
	return base64.RawURLEncoding.EncodeToString(s[:])
}

func answer(call *agentproto.Call, text, code string, isError bool) *agentproto.Result {
	content, _ := json.Marshal([]map[string]string{{"type": "text", "text": text}})
	res := &agentproto.Result{ID: call.ID, Content: content, IsError: isError}
	if code != "" {
		res.StructuredContent, _ = json.Marshal(agentproto.TransferRefusal{Code: code})
	}
	return res
}

// Handler answers calls of the two tools and the relay's transfers.
func (f *Files) Handler(ctx context.Context, call *agentproto.Call) *agentproto.Result {
	switch call.Tool {
	case agentproto.ToolFilesGet:
		var a struct{ Path string }
		_ = json.Unmarshal(call.Arguments, &a)
		f.mu.Lock()
		first := f.describing
		f.mu.Unlock()
		if first != nil {
			first()
		}
		b, ok := f.Get(a.Path)
		if !ok {
			return answer(call, "There is no file at "+a.Path, "", true)
		}
		res := answer(call, a.Path+" is offered", "", false)
		res.File = &agentproto.File{
			Path: a.Path, Name: a.Path[strings.LastIndex(a.Path, "/")+1:], MIMEType: "text/plain",
			Size: int64(len(b)), ModifiedAt: time.Now(), Version: sum(b), SHA256: sum(b),
		}
		return res
	case agentproto.ToolFilesPut:
		return f.put(call)
	case agentproto.TransferTool:
		var a agentproto.TransferArgs
		_ = json.Unmarshal(call.Arguments, &a)
		f.mu.Lock()
		f.transfers = append(f.transfers, a)
		cut := f.CutAt
		f.mu.Unlock()
		if a.Direction == agentproto.TransferReceive {
			return f.receive(ctx, call, a)
		}
		b, _ := f.Get(a.Path)
		if sum(b) != a.Version {
			return answer(call, "The file changed", agentproto.TransferChanged, true)
		}
		if a.Length == 0 {
			return answer(call, "sent", "", false)
		}
		var body io.Reader = bytes.NewReader(b[a.Offset : a.Offset+a.Length])
		if cut > 0 {
			body = io.LimitReader(body, cut)
		}
		if err := a.SendTo(ctx, http.DefaultClient, f.Relay, body); err != nil {
			return answer(call, "broke off", "", true)
		}
		return answer(call, "sent", "", false)
	}
	return nil
}

func (f *Files) put(call *agentproto.Call) *agentproto.Result {
	var a struct {
		Path      string
		Overwrite bool
	}
	_ = json.Unmarshal(call.Arguments, &a)
	if call.Put == nil {
		return answer(call, "no put", "", true)
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if _, there := f.files[a.Path]; there && !a.Overwrite {
		return answer(call, a.Path+" already exists", "", true)
	}
	if call.Put.Stage == agentproto.PutCheck {
		return answer(call, "ready for "+a.Path, "", false)
	}
	b, ok := f.staged[call.Put.Upload]
	if !ok && call.Put.Upload != "" {
		return answer(call, "the bytes aren't here", "", true)
	}
	delete(f.staged, call.Put.Upload)
	f.files[a.Path] = b
	return answer(call, "wrote "+a.Path, "", false)
}

func (f *Files) receive(ctx context.Context, call *agentproto.Call, a agentproto.TransferArgs) *agentproto.Result {
	body, err := a.ReceiveFrom(ctx, http.DefaultClient, f.Relay)
	if err != nil {
		return answer(call, "broke off", "", true)
	}
	defer func() { _ = body.Close() }()
	b, err := io.ReadAll(body)
	switch {
	case err != nil:
		return answer(call, "broke off", "", true)
	case int64(len(b)) != a.Size || sum(b) != a.SHA256:
		return answer(call, "The bytes aren't the declared file", agentproto.TransferMismatch, true)
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	f.staged[a.Upload] = b
	return answer(call, "received", "", false)
}
