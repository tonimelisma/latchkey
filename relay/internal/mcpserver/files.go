package mcpserver

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"time"

	"github.com/modelcontextprotocol/go-sdk/jsonrpc"
	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/store"
	"github.com/tonimelisma/latchkey/relay/internal/transfer"
)

// Everything Latchkey knows of the MCP extension for files is in this file (ADR 0255): a draft,
// io.modelcontextprotocol/files, whose format can still change. The machines and the transfer
// package know nothing of it.

// filesExtension is its name in capabilities and in `_meta`.
const filesExtension = "io.modelcontextprotocol/files"

// claudeHost is the host of Claude's own apps as OAuth clients. Claude moves files only for
// connectors added from its directory, so its apps aren't shown the two tools: there they could
// only fail (Constitution III).
const claudeHost = "claude.ai"

// capabilities are the SDK's defaults and, with files, the extension.
func (s *Server) capabilities() *mcp.ServerCapabilities {
	c := &mcp.ServerCapabilities{Logging: &mcp.LoggingCapabilities{}} //nolint:staticcheck // the SDK's own default, which setting capabilities replaces
	c.AddExtension(tasksExtension, map[string]any{})
	if s.opts.Files != nil {
		c.AddExtension(filesExtension, map[string]any{"upload": map[string]any{}})
	}
	return c
}

// filesFor says whether the app a request comes from is shown the file tools: a known app that
// isn't Claude's.
func filesFor(req mcp.Request) bool {
	extra := req.GetExtra()
	if extra == nil || extra.TokenInfo == nil {
		return false
	}
	host, _ := extra.TokenInfo.Extra[ClientHostExtra].(string)
	return host != "" && host != claudeHost
}

// hideFileTools leaves the file tools out of what other apps are shown, and answers their calls
// as those of any tool that doesn't exist.
func hideFileTools(next mcp.MethodHandler) mcp.MethodHandler {
	return func(ctx context.Context, method string, req mcp.Request) (mcp.Result, error) {
		if call, ok := req.(*mcp.CallToolRequest); ok && call.Params != nil && agentproto.IsFileTool(call.Params.Name) && !filesFor(req) {
			return nil, &jsonrpc.Error{Code: jsonrpc.CodeInvalidParams, Message: fmt.Sprintf("unknown tool %q", call.Params.Name)}
		}
		res, err := next(ctx, method, req)
		if list, ok := res.(*mcp.ListToolsResult); ok && err == nil && !filesFor(req) {
			shown := *list
			shown.Tools = slices.DeleteFunc(slices.Clone(list.Tools), func(t *mcp.Tool) bool { return agentproto.IsFileTool(t.Name) })
			return &shown, nil
		}
		return res, err
	}
}

// withoutFileTools is the machines as an app that isn't shown the file tools sees them.
func withoutFileTools(ms []machine) []machine {
	out := slices.Clone(ms)
	for i := range out {
		out[i].Tools = slices.DeleteFunc(slices.Clone(out[i].Tools), func(t *mcp.Tool) bool { return agentproto.IsFileTool(t.Name) })
	}
	return out
}

// declares says whether the request says its app can do what (upload or download). Only the
// protocol without sessions has the extension, and an unknown revision of it is another format.
func declares(req *mcp.CallToolRequest, what string) bool {
	if req.ProtocolVersion() < firstStatelessVersion {
		return false
	}
	caps := req.ClientCapabilities()
	if caps == nil {
		return false
	}
	settings, _ := caps.Extensions[filesExtension].(map[string]any)
	if _, other := settings["revision"]; other {
		return false
	}
	v, ok := settings[what]
	return ok && v != nil
}

// undeclared is the error for an app that can't do what the call needs. Its data is written out
// here because the library's type always adds "roots" to it, which the tools don't need.
func undeclared(what string) error {
	data, err := json.Marshal(map[string]any{"requiredCapabilities": map[string]any{
		"extensions": map[string]any{filesExtension: map[string]any{what: map[string]any{}}},
	}})
	if err != nil {
		return err
	}
	return &jsonrpc.Error{
		Code: mcp.CodeMissingRequiredClientCapabilities, Data: data,
		Message: "This app can't " + what + " files with this connector, so the tool didn't run.",
	}
}

// digest is a SHA-256 as the extension writes it.
type digest struct {
	Algorithm string `json:"algorithm"`
	Value     string `json:"value"`
}

type downloadTarget struct {
	Name        string  `json:"name"`
	MIMEType    string  `json:"mimeType"`
	Size        int64   `json:"size"`
	Digest      *digest `json:"digest,omitempty"`
	URL         string  `json:"url"`
	Credentials string  `json:"credentials"`
	ExpiresAt   string  `json:"expiresAt"`
}

type uploadTarget struct {
	FileID      string            `json:"fileId"`
	URL         string            `json:"url"`
	Headers     map[string]string `json:"headers"`
	Credentials string            `json:"credentials"`
	ExpiresAt   string            `json:"expiresAt"`
}

func filesMeta(name string, targets any) mcp.Meta {
	return mcp.Meta{filesExtension: map[string]any{name: targets}}
}

func (s *Server) owner(req *mcp.CallToolRequest, userID, device string) transfer.Owner {
	o := transfer.Owner{User: userID, Device: device}
	if x := req.GetExtra(); x != nil && x.TokenInfo != nil {
		o.Grant, _ = x.TokenInfo.Extra[GrantExtra].(string)
	}
	return o
}

// stillAllowed looks, after an address was made, whether its app still has access. The app's access
// may have ended while the machine answered, when there was no address yet to end; one that ends
// later ends the address with it.
func (s *Server) stillAllowed(ctx context.Context, o transfer.Owner) bool {
	live, err := s.store.HasGrant(ctx, o.User, o.Grant, s.opts.Now())
	if err != nil || !live {
		s.opts.Files.End(o.User, o.Grant)
		return false
	}
	return true
}

const accessEndedText = "This app's access to Latchkey has ended, so no address was made."

const tooManyFilesText = "Too many files are waiting to be fetched or sent on this account. Nothing was done; try again in an hour."

// getFile answers files_get: the machine describes the file, and the result carries an address
// for its bytes. The address is added after the call's trace is written, so no record has it.
func (s *Server) getFile(userID string) mcp.ToolHandler {
	return func(ctx context.Context, req *mcp.CallToolRequest) (*mcp.CallToolResult, error) {
		if !declares(req, "download") {
			return nil, undeclared("download")
		}
		done := s.run(ctx, req, userID, agentproto.ToolFilesGet, step{})
		if done.machine == nil || done.result.IsError {
			return done.result, nil
		}
		f := done.machine.File
		if f == nil || f.Path == "" || f.Name == "" || f.Version == "" || f.Size < 0 {
			return errorResult("The machine's answer didn't describe the file, so there is nothing to fetch."), nil
		}
		if f.MIMEType == "" {
			f.MIMEType = "application/octet-stream"
		}
		owner := s.owner(req, userID, done.device)
		address, ends, err := s.opts.Files.OfferDownload(owner, *f)
		if err != nil {
			return errorResult(tooManyFilesText), nil
		}
		if !s.stillAllowed(ctx, owner) {
			return errorResult(accessEndedText), nil
		}
		t := downloadTarget{
			Name: f.Name, MIMEType: f.MIMEType, Size: f.Size, URL: address,
			Credentials: "omit", ExpiresAt: ends.UTC().Format(time.RFC3339),
		}
		if validSHA256(f.SHA256) {
			t.Digest = &digest{Algorithm: "sha-256", Value: f.SHA256}
		}
		done.result.Meta = filesMeta("downloads", []downloadTarget{t})
		return done.result, nil
	}
}

// fileInput is the `file` argument of files_put.
type fileInput struct {
	ID       string          `json:"id"`
	MIMEType string          `json:"mimeType"`
	Size     *int64          `json:"size"`
	Digest   *digest         `json:"digest"`
	Data     json.RawMessage `json:"data"`
}

// emptySHA256 is the SHA-256 of no bytes.
var emptySHA256 = func() string {
	sum := sha256.Sum256(nil)
	return base64.RawURLEncoding.EncodeToString(sum[:])
}()

func validSHA256(v string) bool {
	b, err := base64.RawURLEncoding.Strict().DecodeString(v)
	return err == nil && len(b) == sha256.Size
}

// problem says what is wrong with the argument; "" when nothing is.
func (f *fileInput) problem() string {
	switch {
	case f == nil || f.ID == "" || len([]rune(f.ID)) > 128 || f.MIMEType == "" || f.Size == nil || *f.Size < 0:
		return "file needs an id (1 to 128 characters), a mimeType, a size in bytes and a digest."
	case *f.Size > agentproto.MaxTransferBytes:
		return fmt.Sprintf("The file has %d bytes; files_put takes at most %d.", *f.Size, int64(agentproto.MaxTransferBytes))
	case len(f.Data) > 0 && (*f.Size > 0 || string(f.Data) != `""`):
		return "files_put doesn't take the file's bytes in the call. Leave data out; the app sends them to the address it gets."
	case f.Digest == nil || f.Digest.Algorithm != "sha-256" || !validSHA256(f.Digest.Value):
		return `file.digest must be the file's SHA-256: {"algorithm": "sha-256", "value": base64url without padding}.`
	case *f.Size == 0 && f.Digest.Value != emptySHA256:
		return "The file's size is 0, but its digest isn't that of an empty file."
	}
	return ""
}

// putFile answers files_put, which an app calls twice: the first call checks the destination on
// the machine and gives an address for the bytes; the second, with the requestState of the
// first, gives the file that arrived its name. An empty file takes one call.
func (s *Server) putFile(userID string) mcp.ToolHandler {
	return func(ctx context.Context, req *mcp.CallToolRequest) (*mcp.CallToolResult, error) {
		var args struct {
			File *fileInput `json:"file"`
		}
		bad := json.Unmarshal(req.Params.Arguments, &args) != nil
		if req.Params.RequestState != "" {
			return s.finishPut(ctx, req, userID)
		}
		problem := args.File.problem()
		if bad && problem == "" {
			problem = "The arguments couldn't be read."
		}
		if problem != "" {
			return s.refusePut(ctx, req, userID, problem), nil
		}
		if *args.File.Size == 0 {
			return s.run(ctx, req, userID, agentproto.ToolFilesPut, step{put: &agentproto.Put{Stage: agentproto.PutFinish}}).result, nil
		}
		if !declares(req, "upload") {
			return nil, undeclared("upload")
		}
		done := s.run(ctx, req, userID, agentproto.ToolFilesPut, step{put: &agentproto.Put{Stage: agentproto.PutCheck}})
		if done.machine == nil || done.result.IsError {
			return done.result, nil
		}
		hash, err := callHash(req)
		if err != nil {
			return errorResult("The arguments couldn't be read."), nil
		}
		owner := s.owner(req, userID, done.device)
		offer, err := s.opts.Files.OfferUpload(owner, *args.File.Size, args.File.Digest.Value, hash)
		if err != nil {
			return errorResult(tooManyFilesText), nil
		}
		if !s.stillAllowed(ctx, owner) {
			return errorResult(accessEndedText), nil
		}
		return &mcp.CallToolResult{RequestState: offer.State, Meta: filesMeta("uploads", []uploadTarget{{
			FileID: args.File.ID, URL: offer.Address, Credentials: "omit", ExpiresAt: offer.Ends.UTC().Format(time.RFC3339),
			// Not the file's own type: a JSON file would be read as a request on the way.
			Headers: map[string]string{"Content-Type": "application/octet-stream"},
		}})}, nil
	}
}

func (s *Server) finishPut(ctx context.Context, req *mcp.CallToolRequest, userID string) (*mcp.CallToolResult, error) {
	hash, err := callHash(req)
	if err != nil {
		return nil, badState()
	}
	id, device, err := s.opts.Files.TakeUpload(userID, s.owner(req, userID, "").Grant, req.Params.RequestState, hash)
	switch {
	case errors.Is(err, transfer.ErrNotArrived):
		return s.refusePut(ctx, req, userID, "The file's bytes haven't arrived at the machine, so nothing was written."), nil
	case err != nil:
		return nil, badState()
	}
	return s.run(ctx, req, userID, agentproto.ToolFilesPut, step{
		device: device, put: &agentproto.Put{Stage: agentproto.PutFinish, Upload: id},
	}).result, nil
}

func badState() error {
	return &jsonrpc.Error{
		Code:    jsonrpc.CodeInvalidParams,
		Message: "requestState isn't this call's, was used already, or is too old. Call files_put again without it.",
	}
}

// refusePut answers a files_put the relay refused, audited and traced like any call; the trace
// never gets bytes an app sent in the call.
func (s *Server) refusePut(ctx context.Context, req *mcp.CallToolRequest, userID, text string) *mcp.CallToolResult {
	start, callID, client := s.opts.Now(), agentproto.NewCallID(), surface(req)
	result := errorResult(text)
	s.audit(ctx, userID, "", callID, client, agentproto.ToolFilesPut, store.OutcomeError, start)
	params := *req.Params
	params.Arguments = withoutData(params.Arguments)
	kept := *req
	kept.Params = &params
	s.trace(userID, start, callID, client, agentproto.ToolFilesPut, &kept, result, store.OutcomeError)
	return result
}

func withoutData(args json.RawMessage) json.RawMessage {
	var m map[string]json.RawMessage
	var f map[string]json.RawMessage
	if json.Unmarshal(args, &m) != nil || json.Unmarshal(m["file"], &f) != nil {
		return json.RawMessage(`{"file":"(unreadable)"}`)
	}
	if _, ok := f["data"]; !ok {
		return args
	}
	f["data"] = json.RawMessage(`"(left out)"`)
	file, err := json.Marshal(f)
	if err != nil {
		return json.RawMessage(`{}`)
	}
	m["file"] = file
	out, err := json.Marshal(m)
	if err != nil {
		return json.RawMessage(`{}`)
	}
	return out
}

// callHash is a hash of the tool and its arguments that doesn't depend on the order of members
// or on how a number is written.
func callHash(req *mcp.CallToolRequest) ([sha256.Size]byte, error) {
	var v any
	if err := json.Unmarshal(req.Params.Arguments, &v); err != nil {
		return [sha256.Size]byte{}, err
	}
	b, err := json.Marshal(v) // sorts the members
	if err != nil {
		return [sha256.Size]byte{}, err
	}
	return sha256.Sum256(append([]byte(req.Params.Name+"\n"), b...)), nil
}

// offering is the machine with that id, for the second call of a files_put: the file is there.
func offering(ms []machine, tool, device string) (machine, string) {
	for _, m := range ms {
		if m.Device.ID == device && m.tool(tool) != nil {
			return m, ""
		}
	}
	return machine{}, "The machine the file was sent to doesn't offer " + tool + " any more. Nothing was written."
}
