package agentproto

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// Whole files between a connected app and a machine (docs/design/contracts/agent-protocol.md,
// "File transfers"; ADR 0255). The WebSocket carries only the request for a transfer, as a call of
// a tool no machine may list; the bytes go through an HTTPS request the machine makes to the relay
// itself, so a big file never delays another call and nothing dials in to the machine.
const (
	// ToolFilesGet and ToolFilesPut are the tools whose results the relay turns into addresses for
	// a file's bytes.
	ToolFilesGet = "files_get"
	ToolFilesPut = "files_put"

	// TransferTool is the tool the relay calls for a file's bytes; reserved (SoundTools).
	TransferTool = "latchkey_transfer"
	// TransferPath is where the machine sends or gets the bytes: this and the transfer's id.
	TransferPath = "/agent/v1/transfers/"

	// MaxTransferBytes is the largest file that is moved.
	MaxTransferBytes = 2 << 30
	// MaxTransferTime bounds one transfer, and TransferIdle a pause in it.
	MaxTransferTime = 30 * time.Minute
	TransferIdle    = 30 * time.Second
	// StagedFor is how long a machine keeps a file that arrived for a files_put whose second call
	// hasn't come: longer than the relay accepts that call.
	StagedFor = 75 * time.Minute
)

// Directions of a transfer (TransferArgs.Direction), as the machine sees them.
const (
	TransferSend    = "send"
	TransferReceive = "receive"
)

// Stages of a files_put (Put.Stage).
const (
	PutCheck  = "check"  // before the bytes: may the file be written there?
	PutFinish = "finish" // the bytes are staged: give the file its name
)

// Codes of a refused transfer (TransferRefusal.Code).
const (
	TransferChanged  = "changed"  // the file isn't the one files_get described any more
	TransferMismatch = "mismatch" // the bytes don't have the size or SHA-256 the app declared
)

// File is a file files_get offers (Result.File).
type File struct {
	// Path is the file's full path on the machine, which the relay gives back in TransferArgs.
	Path       string    `json:"path"`
	Name       string    `json:"name"`
	MIMEType   string    `json:"mime_type"`
	Size       int64     `json:"size"`
	ModifiedAt time.Time `json:"modified_at"`
	// Version is the machine's own mark of this state of the file; any change to the file changes it.
	Version string `json:"version"`
	// SHA256 is base64url without padding; empty when hashing the file would have taken too long.
	SHA256 string `json:"sha256,omitempty"`
}

// Put is the relay's part of a files_put call (Call.Put). Never taken from the app's arguments.
type Put struct {
	Stage string `json:"stage"`
	// Upload names the staged file; empty for an empty file, which has no bytes to stage.
	Upload string `json:"upload,omitempty"`
}

// TransferArgs are the arguments of a TransferTool call.
type TransferArgs struct {
	ID        string `json:"transfer"`
	Token     string `json:"token"` // works for this one request
	Direction string `json:"direction"`

	// Send: Length bytes from Offset of the file at Path, if it still is Version.
	Path    string `json:"path,omitempty"`
	Version string `json:"version,omitempty"`
	Offset  int64  `json:"offset,omitempty"`
	Length  int64  `json:"length,omitempty"`

	// Receive: a file of Size bytes with this SHA256, staged as Upload.
	Upload string `json:"upload,omitempty"`
	Size   int64  `json:"size,omitempty"`
	SHA256 string `json:"sha256,omitempty"`
}

// TransferRefusal is the structured content of a failed TransferTool result.
type TransferRefusal struct {
	Code string `json:"code"`
}

func (a TransferArgs) request(ctx context.Context, relay *url.URL, method string, body io.Reader) (*http.Request, error) {
	u := relay.Scheme + "://" + relay.Host + strings.TrimRight(relay.Path, "/") + TransferPath + url.PathEscape(a.ID)
	req, err := http.NewRequestWithContext(ctx, method, u, body)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+a.Token)
	return req, nil
}

// SendTo sends the bytes of body, exactly a.Length of them, to the relay.
func (a TransferArgs) SendTo(ctx context.Context, client *http.Client, relay *url.URL, body io.Reader) error {
	req, err := a.request(ctx, relay, http.MethodPost, io.NopCloser(body))
	if err != nil {
		return err
	}
	req.ContentLength = a.Length
	req.Header.Set("Content-Type", "application/octet-stream")
	resp, err := client.Do(req)
	if err != nil {
		return withoutAddress(err)
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode/100 != 2 {
		return fmt.Errorf("the relay answered %d", resp.StatusCode)
	}
	return nil
}

// ReceiveFrom gets the bytes from the relay; the caller closes them. Fewer than a.Size of them
// means the transfer broke off.
func (a TransferArgs) ReceiveFrom(ctx context.Context, client *http.Client, relay *url.URL) (io.ReadCloser, error) {
	req, err := a.request(ctx, relay, http.MethodGet, nil)
	if err != nil {
		return nil, err
	}
	resp, err := client.Do(req)
	if err != nil {
		return nil, withoutAddress(err)
	}
	if resp.StatusCode != http.StatusOK || resp.ContentLength != a.Size {
		_ = resp.Body.Close()
		return nil, fmt.Errorf("the relay answered %d with %d bytes", resp.StatusCode, resp.ContentLength)
	}
	return resp.Body, nil
}

// withoutAddress drops the address http.Client puts in its errors.
func withoutAddress(err error) error {
	var u *url.Error
	if errors.As(err, &u) {
		return u.Err
	}
	return err
}

// ValidUpload reports whether id is safe as the name of a staged file.
func ValidUpload(id string) bool {
	return len(id) >= 16 && len(id) <= 64 && strings.Trim(id, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-") == ""
}

// splitTools gives the file tools a list of their own on the wire. A relay from before file transfers
// ignores that field; in the list it knows, it would show Claude two tools that can only fail.
func splitTools(all []*mcp.Tool) (tools, files []*mcp.Tool) {
	if all != nil {
		tools = []*mcp.Tool{}
	}
	for _, t := range all {
		if t != nil && IsFileTool(t.Name) {
			files = append(files, t)
		} else {
			tools = append(tools, t)
		}
	}
	return tools, files
}

// joinTools undoes splitTools, refuses too long a list, and leaves out the tools that break a rule.
func joinTools(tools, files *[]*mcp.Tool) ([]LeftOutTool, error) {
	for _, t := range *files {
		if t == nil || !IsFileTool(t.Name) {
			return nil, fmt.Errorf("%w: file_tools has another tool", ErrProtocolViolation)
		}
	}
	all := append(*tools, *files...)
	if len(all) > MaxTools {
		return nil, fmt.Errorf("%w: more than %d tools", ErrProtocolViolation, MaxTools)
	}
	sound, leftOut := SoundTools(all)
	if sound == nil && *tools != nil {
		sound = []*mcp.Tool{}
	}
	*tools, *files = sound, nil
	return leftOut, nil
}

// IsFileTool reports whether a tool is one of those two.
func IsFileTool(name string) bool { return name == ToolFilesGet || name == ToolFilesPut }
