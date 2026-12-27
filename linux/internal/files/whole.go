package files

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"math"
	"mime"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	"golang.org/x/sys/unix"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// Whole files to and from a connected app (docs/design/files.md, "Whole files"): files_get
// describes a file, files_put checks a place and later gives the arrived file its name there, and
// Transfer moves the bytes when the relay asks, over an HTTPS request of this server's own.

func (f *Files) getTool() tools.Tool {
	return tools.Tool{
		Def: tools.Make(tools.Spec{
			Name: agentproto.ToolFilesGet, Title: "Get a File",
			Description: "Gives this app a file from the server as it is, whatever its type, up to 2 GB: the app gets the bytes, not you. " +
				"To read what a file says, use files_read.",
			Input: map[string]any{"path": tools.String("The file")}, Required: []string{"path"}, ReadOnly: true, DeadlineMS: 30_000,
		}),
		Run: f.get,
	}
}

func (f *Files) putTool() tools.Tool {
	file := map[string]any{
		"type":        "object",
		"description": "The file to put on the server, up to 2 GB. The app fills this in and sends the bytes itself.",
		"x-mcp-file":  map[string]any{"maxSize": float64(agentproto.MaxTransferBytes)},
		"properties": map[string]any{
			"id":       map[string]any{"type": "string", "minLength": 1, "maxLength": 128},
			"name":     map[string]any{"type": "string"},
			"mimeType": map[string]any{"type": "string"},
			"size":     map[string]any{"type": "integer", "minimum": 0, "maximum": float64(agentproto.MaxTransferBytes)},
			"digest": map[string]any{
				"type":       "object",
				"properties": map[string]any{"algorithm": map[string]any{"type": "string", "const": "sha-256"}, "value": map[string]any{"type": "string"}},
				"required":   []any{"algorithm", "value"},
			},
		},
		"required": []any{"id", "mimeType", "size", "digest"},
	}
	return tools.Tool{
		Def: tools.Make(tools.Spec{
			Name: agentproto.ToolFilesPut, Title: "Put a File",
			Description: "Puts a file from this app on the server as it is, whatever its type, up to 2 GB. path is the file's full new name, not a folder; " +
				"missing folders are made. An existing file is replaced only with overwrite. The file appears under its name only once all of it has arrived and matches its checksum.",
			Input: map[string]any{
				"file":      file,
				"path":      tools.String("Where the file goes, its name included"),
				"overwrite": tools.Bool("Replace an existing file"),
			},
			Required: []string{"file", "path"}, Destructive: true, DeadlineMS: 60_000,
		}),
		Run: f.put,
	}
}

// versionOf marks a state of a file: which file it is, its size, and when it last changed. The
// change time is in it because a program can set the modified time back, and not that one.
func versionOf(file *os.File) (string, error) {
	var s unix.Stat_t
	if err := unix.Fstat(int(file.Fd()), &s); err != nil { //nolint:gosec // a file descriptor fits an int
		return "", err
	}
	return fmt.Sprintf("%x-%x-%x-%x-%x", s.Dev, s.Ino, s.Size, unix.TimespecToNsec(s.Mtim), unix.TimespecToNsec(s.Ctim)), nil
}

// openWhole opens a file to give away, after files_read's rules.
func (f *Files) openWhole(path string) (*os.File, fs.FileInfo, *tools.Result) {
	no := func(r tools.Result) (*os.File, fs.FileInfo, *tools.Result) { return nil, nil, &r }
	if f.isSecret(path) {
		return no(secret(path))
	}
	info, err := os.Stat(path)
	switch {
	case err != nil:
		return no(tools.Failf("%s", describeErr(path, err)))
	case info.IsDir():
		return no(tools.Failf("%s is a folder; get its files one by one, or pack it into one with Shell (tar) and get that.", path))
	case !info.Mode().IsRegular():
		return no(tools.Failf("%s isn't a regular file (it's a %s).", path, info.Mode().Type()))
	case info.Size() > agentproto.MaxTransferBytes:
		return no(tools.Failf("%s is %s; the most that can be given is 2 GB.", path, size(info.Size())))
	}
	file, err := os.Open(path) //nolint:gosec // Files opens the paths Claude names, by design (FR-1040)
	if err != nil {
		return no(tools.Failf("%s", describeErr(path, err)))
	}
	return file, info, nil
}

func (f *Files) get(ctx context.Context, a tools.Args) tools.Result {
	p, err := a.String("path")
	if err != nil {
		return tools.Failf("%v", err)
	}
	if strings.TrimSpace(p) == "" {
		return tools.Failf("Give the file's path.")
	}
	path := f.resolve(p)
	file, info, no := f.openWhole(path)
	if no != nil {
		return *no
	}
	defer func() { _ = file.Close() }()
	version, err := versionOf(file)
	if err != nil {
		return tools.Failf("%s", describeErr(path, err))
	}
	head := make([]byte, 512)
	n, _ := file.ReadAt(head, 0)
	kind := mime.TypeByExtension(filepath.Ext(path))
	if kind == "" {
		kind = http.DetectContentType(head[:n])
	}
	hashCtx, cancel := context.WithTimeout(ctx, f.HashTime)
	defer cancel()
	sum, err := sha256Of(hashCtx, file)
	if err != nil && hashCtx.Err() == nil {
		return tools.Failf("%s", describeErr(path, err))
	}
	if now, err := versionOf(file); err != nil || now != version {
		return tools.Failf("%s changed while it was being read: something is writing to it now. Try again once that is done.", path)
	}
	r := tools.Text(fmt.Sprintf("%s (%s, modified %s) is ready for this app to fetch.", path, size(info.Size()), info.ModTime().Format("2006-01-02 15:04:05 MST")))
	r.File = &agentproto.File{
		Path: path, Name: filepath.Base(path), MIMEType: kind, Size: info.Size(), ModifiedAt: info.ModTime(), Version: version, SHA256: sum,
	}
	return r
}

// sha256Of is the checksum as the protocol writes it, "" when ctx ended first.
func sha256Of(ctx context.Context, r io.Reader) (string, error) {
	h := sha256.New()
	if _, err := io.Copy(h, untilDone{ctx, r}); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(h.Sum(nil)), nil
}

// untilDone reads until ctx ends.
type untilDone struct {
	ctx context.Context
	r   io.Reader
}

func (u untilDone) Read(b []byte) (int, error) {
	if err := u.ctx.Err(); err != nil {
		return 0, err
	}
	return u.r.Read(b)
}

// put runs the two halves of a files_put; the relay says which.
func (f *Files) put(ctx context.Context, a tools.Args) tools.Result {
	stage := tools.PutOf(ctx)
	if stage == nil {
		return tools.Failf("The relay didn't say how to take the file: it needs an update (its operator does that). Nothing was written.")
	}
	want, err := declared(a)
	if err != nil {
		return tools.Failf("%v. Nothing was written.", err)
	}
	p, err := a.String("path")
	if err != nil {
		return tools.Failf("%v", err)
	}
	if strings.TrimSpace(p) == "" || strings.HasSuffix(strings.TrimSpace(p), "/") {
		return tools.Failf("Give the path the file gets, its name included.")
	}
	overwrite, err := a.Bool("overwrite", false)
	if err != nil {
		return tools.Failf("%v", err)
	}
	path := f.resolve(p)
	finish := stage.Stage == agentproto.PutFinish
	var staged string
	if finish && want.size > 0 {
		file, ok := f.incoming.take(stage.Upload)
		if !ok {
			return tools.Failf("The file's bytes aren't on the server any more, so %s wasn't written. Send the file again.", path)
		}
		defer func() { _ = os.Remove(file.path) }() // gone already once it has its name
		if file.wanted != want {
			return tools.Failf("The bytes that arrived aren't the file this call names, so %s wasn't written.", path)
		}
		staged = file.path
	}
	old, no := f.mayPut(path, want.size, overwrite)
	if no != nil {
		return *no
	}
	switch {
	case stage.Stage == agentproto.PutCheck:
		return tools.Text(path + " can be written.")
	case !finish:
		return tools.Failf("The relay asked for something this version of Latchkey doesn't know (%q). Nothing was written.", stage.Stage)
	}
	if want.size == 0 {
		if staged, err = f.incoming.empty(); err != nil {
			return tools.Failf("%s", describeErr(path, err))
		}
		defer func() { _ = os.Remove(staged) }()
	}
	mode := fs.FileMode(0o666) &^ umask
	if old != nil {
		mode = old.Mode().Perm()
	}
	switch err := place(staged, realPath(path), mode, overwrite); {
	case errors.Is(err, fs.ErrExist):
		return exists(path)
	case err != nil:
		return tools.Failf("%s wasn't written: %s", path, describeErr(path, err))
	}
	verb := "Saved"
	if old != nil {
		verb = "Replaced"
	}
	return tools.Text(fmt.Sprintf("%s %s (%s).", verb, path, size(want.size)))
}

// umask is what the system takes from a new file's permissions. Read once, before anything runs
// beside it: asking means setting it.
var umask = func() fs.FileMode {
	old := syscall.Umask(0o077)
	syscall.Umask(old)
	return fs.FileMode(old) & fs.ModePerm //nolint:gosec // twelve bits
}()

// wanted is the file an app says it sends.
type wanted struct {
	size   int64
	sha256 string
}

func declared(a tools.Args) (wanted, error) {
	file, _ := a["file"].(map[string]any)
	n, isNumber := file["size"].(float64)
	digest, _ := file["digest"].(map[string]any)
	sum, _ := digest["value"].(string)
	if !isNumber || n < 0 || n > agentproto.MaxTransferBytes || n != math.Trunc(n) || sum == "" {
		return wanted{}, errors.New("file must describe the file: its size, up to 2 GB, and its SHA-256")
	}
	return wanted{int64(n), sum}, nil
}

func exists(path string) tools.Result {
	return tools.Failf("%s already exists; pass overwrite to replace it. Nothing was written.", path)
}

// mayPut checks the place: old is the file that is replaced, if any.
func (f *Files) mayPut(path string, n int64, overwrite bool) (old fs.FileInfo, no *tools.Result) {
	refuse := func(r tools.Result) (fs.FileInfo, *tools.Result) { return nil, &r }
	if f.isOwn(path, true) {
		return refuse(tools.Failf("%s is one of Latchkey's own files, or holds them; Files never changes them.", path))
	}
	info, err := os.Stat(path)
	switch {
	case err == nil && info.IsDir():
		return refuse(tools.Failf("%s is a folder; give the path with the file's name.", path))
	case err == nil && !info.Mode().IsRegular():
		return refuse(tools.Failf("%s isn't a regular file (it's a %s).", path, info.Mode().Type()))
	case err == nil && !overwrite:
		return refuse(exists(path))
	case err == nil:
		old = info
	case !errors.Is(err, fs.ErrNotExist):
		return refuse(tools.Failf("%s", describeErr(path, err)))
	}
	// The nearest folder there is: the missing ones are made in it.
	folder := filepath.Dir(realPath(path))
	for {
		info, err := os.Stat(folder)
		if err == nil && !info.IsDir() {
			return refuse(tools.Failf("%s isn't a folder, so nothing can be put in it.", folder))
		}
		if err == nil || folder == "/" {
			break
		}
		folder = filepath.Dir(folder)
	}
	if err := unix.Access(folder, unix.W_OK|unix.X_OK); err != nil {
		return refuse(tools.Failf("Nothing can be written in %s: %v (Files never uses sudo; Shell can, where allowed).", folder, err))
	}
	for _, place := range []string{folder, f.incoming.dir} {
		if free, ok := freeSpace(place); ok && free < uint64(n) { //nolint:gosec // n isn't negative
			return refuse(tools.Failf("The disk with %s has %s free, too little for a file of %s. Nothing was written.", place, size(int64(min(free, math.MaxInt64))), size(n))) //nolint:gosec // bounded
		}
	}
	return old, nil
}

func freeSpace(folder string) (uint64, bool) {
	var s unix.Statfs_t
	if unix.Statfs(folder, &s) != nil {
		return 0, false
	}
	return uint64(s.Bavail) * uint64(s.Bsize), true //nolint:gosec,unconvert // the types differ by system; neither is negative
}

// place gives a whole file its name in one step, so nobody ever sees part of it there. On another
// disk it is copied next to its place first, under a hidden name.
func place(from, to string, mode fs.FileMode, overwrite bool) error {
	if err := os.MkdirAll(filepath.Dir(to), 0o755); err != nil { //nolint:gosec // the Owner's own folder, made as mkdir makes it (the umask applies)
		return err
	}
	if err := os.Chmod(from, mode); err != nil {
		return err
	}
	err := name(from, to, overwrite)
	if !errors.Is(err, syscall.EXDEV) {
		return err
	}
	src, err := os.Open(from) //nolint:gosec // Latchkey's own file
	if err != nil {
		return err
	}
	defer func() { _ = src.Close() }()
	near, err := os.CreateTemp(filepath.Dir(to), ".latchkey-*.part")
	if err != nil {
		return err
	}
	defer func() { _ = os.Remove(near.Name()) }() // gone already once it has its name
	_, err = io.Copy(near, src)
	if err = errors.Join(err, near.Chmod(mode), near.Sync(), near.Close()); err != nil {
		return err
	}
	return name(near.Name(), to, overwrite)
}

// name moves a file on the same disk. Without overwrite it is linked to its new name, which fails
// when something has that name, where a rename would replace it.
func name(from, to string, overwrite bool) error {
	if overwrite {
		return os.Rename(from, to)
	}
	err := os.Link(from, to)
	switch {
	case err == nil:
		return os.Remove(from)
	case errors.Is(err, syscall.EPERM), errors.Is(err, syscall.ENOTSUP), errors.Is(err, syscall.EMLINK):
		// A disk without links (FAT): only another program making the file this instant is missed.
		if _, err := os.Lstat(to); err == nil {
			return fs.ErrExist
		}
		return os.Rename(from, to)
	}
	return err
}

// incoming is the folder where a file waits, whole and checked, for the files_put that names it.
type incoming struct {
	dir string

	mu     sync.Mutex
	staged map[string]arrived
}

type arrived struct {
	wanted
	path string
}

// CleanUp removes files that waited when the program last stopped: nothing names them any more.
func (f *Files) CleanUp() error { return os.RemoveAll(f.incoming.dir) }

func (i *incoming) take(upload string) (arrived, bool) {
	i.mu.Lock()
	defer i.mu.Unlock()
	a, ok := i.staged[upload]
	delete(i.staged, upload)
	return a, ok
}

func (i *incoming) empty() (string, error) {
	if err := os.MkdirAll(i.dir, 0o700); err != nil {
		return "", err
	}
	file, err := os.CreateTemp(i.dir, "empty-*")
	if err != nil {
		return "", err
	}
	return file.Name(), file.Close()
}

// keep holds a file for agentproto.StagedFor.
func (i *incoming) keep(upload string, a arrived) {
	i.mu.Lock()
	defer i.mu.Unlock()
	if i.staged == nil {
		i.staged = map[string]arrived{}
	}
	i.staged[upload] = a
	time.AfterFunc(agentproto.StagedFor, func() {
		if a, ok := i.take(upload); ok {
			_ = os.Remove(a.path)
		}
	})
}

// client makes a transfer's request. It follows no redirect: the token is for the relay alone.
var client = &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}

// Moved is a transfer for the activity log: which file, how much of it, and how it went.
type Moved struct {
	Path string // "" for a file that arrives: its name comes with files_put
	Size int64
	Sent bool
}

// Transfer moves the bytes the relay asks for. The level decides the direction: reading files is
// enough to send one, and changing them is needed to take one.
func (f *Files) Transfer(ctx context.Context, level string, relay *url.URL, a agentproto.TransferArgs) (tools.Result, Moved) {
	switch a.Direction {
	case agentproto.TransferSend:
		m := Moved{Path: a.Path, Size: a.Length, Sent: true}
		if level != config.FilesRead && level != config.FilesWrite {
			return tools.Failf("Files isn't turned on on this server."), m
		}
		return f.send(ctx, relay, a), m
	case agentproto.TransferReceive:
		m := Moved{Size: a.Size}
		if level != config.FilesWrite {
			return tools.Failf("Changing files isn't turned on on this server."), m
		}
		return f.receive(ctx, relay, a), m
	}
	return tools.Failf("The relay asked for a transfer this version of Latchkey doesn't know (%q).", a.Direction), Moved{}
}

func refusal(code, format string, a ...any) tools.Result {
	r := tools.Failf(format, a...)
	r.Refusal = code
	return r
}

func (f *Files) send(ctx context.Context, relay *url.URL, a agentproto.TransferArgs) tools.Result {
	file, info, no := f.openWhole(a.Path)
	if no != nil {
		return *no
	}
	defer func() { _ = file.Close() }()
	changed := refusal(agentproto.TransferChanged, "%s changed since files_get described it.", a.Path)
	if v, err := versionOf(file); err != nil || v != a.Version {
		return changed
	}
	if a.Offset < 0 || a.Length < 0 || a.Offset > info.Size()-a.Length {
		return tools.Failf("%s has no such part.", a.Path)
	}
	if a.Length > 0 {
		body := &unchanged{file: file, version: a.Version, at: a.Offset, left: a.Length}
		err := a.SendTo(ctx, client, relay, body)
		if body.changed.Load() {
			return changed
		}
		if err != nil {
			return tools.Failf("Sending %s broke off: %v", a.Path, err)
		}
	}
	return tools.Text("Sent.")
}

func (f *Files) receive(ctx context.Context, relay *url.URL, a agentproto.TransferArgs) tools.Result {
	if !agentproto.ValidUpload(a.Upload) || a.Size <= 0 || a.Size > agentproto.MaxTransferBytes {
		return tools.Failf("The relay asked for a file this server can't take.")
	}
	body, err := a.ReceiveFrom(ctx, client, relay)
	if err != nil {
		return tools.Failf("The file didn't arrive: %v", err)
	}
	defer func() { _ = body.Close() }()
	if err := os.MkdirAll(f.incoming.dir, 0o700); err != nil {
		return tools.Failf("The file can't be kept: %v", err)
	}
	whole := filepath.Join(f.incoming.dir, a.Upload)
	part, err := os.CreateTemp(f.incoming.dir, "arriving-*.part")
	if err != nil {
		return tools.Failf("The file can't be kept: %v", err)
	}
	defer func() { _ = os.Remove(part.Name()) }() // gone already once it is whole
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(part, h), io.LimitReader(body, a.Size))
	if err = errors.Join(err, part.Sync(), part.Close()); err != nil {
		return tools.Failf("The file didn't arrive whole, and what came of it was deleted: %v", err)
	}
	sum := base64.RawURLEncoding.EncodeToString(h.Sum(nil))
	if n != a.Size || sum != a.SHA256 {
		return refusal(agentproto.TransferMismatch, "The bytes that arrived aren't the file the app described, and were deleted.")
	}
	if err := os.Rename(part.Name(), whole); err != nil {
		return tools.Failf("The file can't be kept: %v", err)
	}
	f.incoming.keep(a.Upload, arrived{wanted{a.Size, sum}, whole})
	return tools.Text("Received.")
}
