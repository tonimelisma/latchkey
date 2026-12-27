package server

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"io"
	"log/slog"
	"math/rand/v2"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/testagent"
)

// filesApp is a connected app that speaks the files extension, by hand: raw requests of the
// protocol without sessions, so the tests see the wire format and not a library's reading of it.
type filesApp struct {
	*harness
	o      *owner
	access string
	files  *testagent.Files
	agent  *testagent.Agent
	conn   *testagent.Conn
	log    *bytes.Buffer
}

const (
	otherCallback = "https://other-app.example/callback"
	bothWays      = `{"upload":{},"download":{}}`
)

func newFilesApp(t *testing.T, callback string) *filesApp {
	t.Helper()
	log := &bytes.Buffer{}
	h := newHarness(t, func(o *Options) { o.Logger = slog.New(slog.NewTextHandler(log, nil)) })
	o := h.owner("owner@example.com")
	a := &filesApp{harness: h, o: o, files: testagent.NewFiles(h.base), log: log}
	a.agent = o.mac(agentproto.FeatureReceived)
	a.agent.Tools = append(a.agent.Tools, a.files.Tools()...)
	a.agent.Handler = a.files.Handler
	a.conn = h.dial(a.agent)
	a.access, _ = o.approve(h.registerClient(callback), callback)
	require.Eventually(t, func() bool {
		return strings.Contains(a.rpc("tools/call", `"name":"machines","arguments":{}`, "").body, "battery_status")
	}, 5*time.Second, 20*time.Millisecond)
	return a
}

// rpc sends one request of protocol 2026-07-28; declared is the files extension's settings in
// the client's capabilities, "" for none.
func (a *filesApp) rpc(method, params, declared string) reply {
	a.t.Helper()
	caps := "{}"
	if declared != "" {
		caps = `{"extensions":{"io.modelcontextprotocol/files":` + declared + `}}`
	}
	if params != "" {
		params += ","
	}
	head := mcpHeaders(a.access)
	head["MCP-Protocol-Version"], head["Mcp-Method"] = "2026-07-28", method
	var p struct {
		Name string `json:"name"`
	}
	_ = json.Unmarshal([]byte("{"+strings.TrimSuffix(params, ",")+"}"), &p)
	if p.Name != "" {
		head["Mcp-Name"] = p.Name
	}
	return a.do(nil, http.MethodPost, "/mcp", "application/json",
		`{"jsonrpc":"2.0","id":1,"method":"`+method+`","params":{`+params+`"_meta":{`+
			`"io.modelcontextprotocol/protocolVersion":"2026-07-28",`+
			`"io.modelcontextprotocol/clientInfo":{"name":"other","version":"1"},`+
			`"io.modelcontextprotocol/clientCapabilities":`+caps+`}}}`, head)
}

type filesResult struct {
	Result struct {
		ResultType    string          `json:"resultType"`
		RequestState  string          `json:"requestState"`
		InputRequests json.RawMessage `json:"inputRequests"`
		IsError       bool            `json:"isError"`
		Content       []struct {
			Text string `json:"text"`
		} `json:"content"`
		Meta struct {
			Files struct {
				Downloads []map[string]any `json:"downloads"`
				Uploads   []map[string]any `json:"uploads"`
			} `json:"io.modelcontextprotocol/files"`
		} `json:"_meta"`
	} `json:"result"`
	Error struct {
		Code int             `json:"code"`
		Data json.RawMessage `json:"data"`
	} `json:"error"`
}

func (r reply) files(t *testing.T) filesResult {
	t.Helper()
	body := r.body
	if i := strings.Index(body, "data: {"); i >= 0 {
		body = strings.SplitN(body[i+len("data: "):], "\n", 2)[0]
	}
	var out filesResult
	require.NoError(t, json.Unmarshal([]byte(body), &out), r.body)
	return out
}

func (f filesResult) text() string {
	var b strings.Builder
	for _, c := range f.Result.Content {
		b.WriteString(c.Text + "\n")
	}
	return b.String()
}

func (a *filesApp) get(path string) filesResult {
	return a.rpc("tools/call", `"name":"files_get","arguments":{"path":"`+path+`"}`, bothWays).files(a.t)
}

func (a *filesApp) address(path string) string {
	a.t.Helper()
	r := a.get(path)
	require.Len(a.t, r.Result.Meta.Files.Downloads, 1, r.text())
	u, _ := r.Result.Meta.Files.Downloads[0]["url"].(string)
	return u
}

func digestOf(b []byte) string {
	s := sha256.Sum256(b)
	return base64.RawURLEncoding.EncodeToString(s[:])
}

func putArgs(path string, b []byte, more string) string {
	raw, _ := json.Marshal(map[string]any{
		"id": "file-1", "name": "x.bin", "mimeType": "application/pdf", "size": len(b),
		"digest": map[string]string{"algorithm": "sha-256", "value": digestOf(b)},
	})
	return `"name":"files_put","arguments":{"path":"` + path + `","file":` + string(raw) + more + `}`
}

func (a *filesApp) put(params, state string) filesResult {
	if state != "" {
		params += `,"requestState":"` + state + `"`
	}
	return a.rpc("tools/call", params, bothWays).files(a.t)
}

// send PUTs the bytes to an upload address.
func (a *filesApp) send(target map[string]any, b []byte) (int, string) {
	a.t.Helper()
	u, _ := target["url"].(string)
	req, err := http.NewRequestWithContext(tctx(a.t), http.MethodPut, u, bytes.NewReader(b))
	require.NoError(a.t, err)
	for k, v := range target["headers"].(map[string]any) {
		req.Header.Set(k, v.(string))
	}
	resp, err := http.DefaultClient.Do(req)
	require.NoError(a.t, err)
	defer func() { _ = resp.Body.Close() }()
	said, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, string(said)
}

func randomBytes(n int) []byte {
	b := make([]byte, n)
	seed := [32]byte{1, 1, 3}
	_, _ = rand.NewChaCha8(seed).Read(b)
	return b
}

// Validates: FR-230, FR-233
func TestAFileIsFetchedWholeAndInParts(t *testing.T) {
	a := newFilesApp(t, otherCallback)
	file := randomBytes(3 << 20)
	a.files.Set("/home/me/report.pdf", file)

	r := a.get("/home/me/report.pdf")
	require.False(t, r.Result.IsError, r.text())
	assert.Equal(t, "complete", r.Result.ResultType)
	d := r.Result.Meta.Files.Downloads[0]
	assert.Equal(t, "report.pdf", d["name"])
	assert.EqualValues(t, len(file), d["size"])
	assert.Equal(t, map[string]any{"algorithm": "sha-256", "value": digestOf(file)}, d["digest"])
	assert.Equal(t, "omit", d["credentials"])
	for k := range d {
		assert.Contains(t, []string{"name", "mimeType", "size", "digest", "url", "credentials", "expiresAt"}, k, "only the extension's fields")
	}
	u := d["url"].(string)
	assert.NotContains(t, r.text(), "/files/", "the address is never in what the model reads")

	whole := a.do(nil, http.MethodGet, u, "", "", nil)
	assert.Equal(t, http.StatusOK, whole.status)
	assert.Equal(t, digestOf(file), digestOf([]byte(whole.body)))
	assert.Equal(t, "application/octet-stream", whole.header.Get("Content-Type"), "never a page on the relay's origin")
	assert.Contains(t, whole.header.Get("Content-Disposition"), "attachment")
	tag := whole.header.Get("ETag")
	assert.Regexp(t, `^"[0-9a-f]+"$`, tag)

	part := a.do(nil, http.MethodGet, u, "", "", map[string]string{"Range": "bytes=1000-1999", "If-Range": tag})
	assert.Equal(t, http.StatusPartialContent, part.status)
	assert.Equal(t, "bytes 1000-1999/3145728", part.header.Get("Content-Range"))
	assert.Equal(t, string(file[1000:2000]), part.body)
	assert.Equal(t, tag, part.header.Get("ETag"))

	asked := len(a.files.Transfers())
	head := a.do(nil, http.MethodHead, u, "", "", nil)
	assert.Equal(t, "3145728", head.header.Get("Content-Length"))
	past := a.do(nil, http.MethodGet, u, "", "", map[string]string{"Range": "bytes=99999999-"})
	assert.Equal(t, http.StatusRequestedRangeNotSatisfiable, past.status)
	assert.Len(t, a.files.Transfers(), asked, "neither needs the machine")
}

// Validates: FR-233
func TestAChangedFileIsNoticedBetweenParts(t *testing.T) {
	a := newFilesApp(t, otherCallback)
	a.files.Set("/a.txt", []byte("the first state"))
	u := a.address("/a.txt")
	assert.Equal(t, http.StatusPartialContent, a.do(nil, http.MethodGet, u, "", "", map[string]string{"Range": "bytes=0-3"}).status)
	a.files.Set("/a.txt", []byte("another state!!"))
	assert.Equal(t, http.StatusGone, a.do(nil, http.MethodGet, u, "", "", map[string]string{"Range": "bytes=4-"}).status)

	a.files.Set("/empty", nil)
	u = a.address("/empty")
	assert.Equal(t, http.StatusOK, a.do(nil, http.MethodGet, u, "", "", nil).status)
	a.files.Set("/empty", []byte("x"))
	assert.Equal(t, http.StatusGone, a.do(nil, http.MethodGet, u, "", "", nil).status)
}

// Validates: FR-234
func TestABrokenDownloadNeverLooksWhole(t *testing.T) {
	a := newFilesApp(t, otherCallback)
	a.files.Set("/big", randomBytes(1<<20))
	u := a.address("/big")
	a.files.CutAt = 300 << 10
	req, err := http.NewRequestWithContext(tctx(t), http.MethodGet, u, nil)
	require.NoError(t, err)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return // cut before the header: as clear
	}
	defer func() { _ = resp.Body.Close() }()
	got, err := io.ReadAll(resp.Body)
	if resp.StatusCode != http.StatusOK { // the machine's failure came before its first byte
		require.Equal(t, http.StatusBadGateway, resp.StatusCode, "%s", got)
		t.Log("refused before the first byte")
		return
	}
	require.Error(t, err, "the app sees the connection cut")
}

// Validates: FR-231, FR-234, FR-235
func TestAFileIsPutInTwoCalls(t *testing.T) {
	a := newFilesApp(t, otherCallback)
	file := randomBytes(2 << 20)
	params := putArgs("/in/x.bin", file, "")

	first := a.put(params, "")
	require.Equal(t, "input_required", first.Result.ResultType, first.text())
	require.NotEmpty(t, first.Result.RequestState)
	assert.Empty(t, first.Result.InputRequests)
	require.Len(t, first.Result.Meta.Files.Uploads, 1)
	target := first.Result.Meta.Files.Uploads[0]
	assert.Equal(t, "file-1", target["fileId"])
	assert.Equal(t, "omit", target["credentials"])
	assert.Equal(t, map[string]any{"Content-Type": "application/octet-stream"}, target["headers"])

	early := a.put(params, first.Result.RequestState)
	assert.True(t, early.Result.IsError, "the bytes haven't arrived")
	_, there := a.files.Get("/in/x.bin")
	assert.False(t, there)

	wrong := bytes.Clone(file)
	wrong[17] ^= 1
	status, _ := a.send(target, wrong)
	assert.Equal(t, http.StatusUnprocessableEntity, status, "other bytes of the same size")
	status, _ = a.send(target, file[1:])
	assert.Equal(t, http.StatusBadRequest, status, "another size")
	status, said := a.send(target, file)
	require.Equal(t, http.StatusNoContent, status, said)
	_, there = a.files.Get("/in/x.bin")
	assert.False(t, there, "no file under its name before the second call")

	other := a.put(putArgs("/in/other.bin", file, ""), first.Result.RequestState)
	assert.Equal(t, -32602, other.Error.Code, "the state is for other arguments")

	// The same arguments with their members in another order.
	raw := `"name":"files_put","arguments":{"file":{"digest":{"value":"` + digestOf(file) + `","algorithm":"sha-256"},` +
		`"size":2097152.0,"mimeType":"application/pdf","name":"x.bin","id":"file-1"},"path":"/in/x.bin"}`
	second := a.put(raw, first.Result.RequestState)
	require.False(t, second.Result.IsError, second.text())
	require.Zero(t, second.Error.Code)
	got, _ := a.files.Get("/in/x.bin")
	assert.Equal(t, digestOf(file), digestOf(got))

	assert.Equal(t, -32602, a.put(params, first.Result.RequestState).Error.Code, "the state works once")
	assert.True(t, a.put(params, "").Result.IsError, "the file exists now")
	assert.Equal(t, "input_required", a.put(putArgs("/in/x.bin", file, `,"overwrite":true`), "").Result.ResultType)
}

// Validates: FR-231
func TestAnEmptyFileIsPutInOneCall(t *testing.T) {
	a := newFilesApp(t, otherCallback)
	r := a.put(putArgs("/empty.txt", nil, ""), "")
	require.False(t, r.Result.IsError, r.text())
	assert.Equal(t, "complete", r.Result.ResultType)
	_, there := a.files.Get("/empty.txt")
	assert.True(t, there)
}

// Validates: FR-232
func TestAnAppThatCantMoveFilesIsTold(t *testing.T) {
	a := newFilesApp(t, otherCallback)
	a.files.Set("/a.txt", []byte("hello"))
	for _, declared := range []string{"", "{}", `{"upload":{},"download":{},"revision":"2099"}`} {
		get := a.rpc("tools/call", `"name":"files_get","arguments":{"path":"/a.txt"}`, declared)
		assert.Equal(t, http.StatusBadRequest, get.status)
		assert.Equal(t, -32021, get.files(t).Error.Code)
		assert.JSONEq(t, `{"requiredCapabilities":{"extensions":{"io.modelcontextprotocol/files":{"download":{}}}}}`,
			string(get.files(t).Error.Data))
		put := a.rpc("tools/call", putArgs("/b", []byte("x"), ""), declared).files(t)
		assert.Equal(t, -32021, put.Error.Code)
		assert.Contains(t, string(put.Error.Data), `"upload"`)
	}
	discover := a.rpc("server/discover", "", "")
	assert.Contains(t, discover.body, `"io.modelcontextprotocol/files":{"upload":{}}`)
	list := a.rpc("tools/list", "", "")
	assert.Contains(t, list.body, `"x-mcp-file"`)
}

// Claude moves files only for connectors from its directory; a tool that can only fail there is
// neither shown nor callable (Constitution III).
//
// Validates: FR-232
func TestClaudesAppsAreNotShownTheFileTools(t *testing.T) {
	a := newFilesApp(t, claudeCallback)
	assert.NotContains(t, a.rpc("tools/list", "", bothWays).body, "files_get")
	assert.NotContains(t, a.rpc("tools/call", `"name":"machines","arguments":{}`, bothWays).body, "files_put")
	a.files.Set("/a.txt", []byte("hello"))
	mine, none := a.get("/a.txt"), a.rpc("tools/call", `"name":"no_such_tool","arguments":{}`, bothWays).files(t)
	assert.Equal(t, none.Error.Code, mine.Error.Code, "as a tool that doesn't exist")
	assert.NotZero(t, mine.Error.Code)
}

// Validates: FR-232
func TestAFilePutIsCheckedBeforeAnything(t *testing.T) {
	a := newFilesApp(t, otherCallback)
	for name, file := range map[string]string{
		"no digest":     `{"id":"1","mimeType":"a/b","size":3}`,
		"a short one":   `{"id":"1","mimeType":"a/b","size":3,"digest":{"algorithm":"sha-256","value":"abc"}}`,
		"the bytes":     `{"id":"1","mimeType":"a/b","size":3,"digest":{"algorithm":"sha-256","value":"` + digestOf([]byte("abc")) + `"},"data":"c2VjcmV0LWJ5dGVz"}`,
		"too big":       `{"id":"1","mimeType":"a/b","size":9999999999999,"digest":{"algorithm":"sha-256","value":"` + digestOf(nil) + `"}}`,
		"not empty":     `{"id":"1","mimeType":"a/b","size":0,"digest":{"algorithm":"sha-256","value":"` + digestOf([]byte("a")) + `"}}`,
		"negative size": `{"id":"1","mimeType":"a/b","size":-1,"digest":{"algorithm":"sha-256","value":"` + digestOf(nil) + `"}}`,
		"not a file":    `"/etc/hosts"`,
	} {
		r := a.put(`"name":"files_put","arguments":{"path":"/x","file":`+file+`}`, "")
		assert.True(t, r.Result.IsError, name)
	}
	for _, l := range a.traceLines(a.o.user.ID) {
		assert.NotContains(t, string(l.Arguments), "c2VjcmV0LWJ5dGVz", "bytes sent in a call aren't recorded")
	}
}

// Validates: FR-236
func TestAddressesEndWithTheAppsAccess(t *testing.T) {
	a := newFilesApp(t, otherCallback)
	a.files.Set("/a.txt", []byte("hello"))
	u := a.address("/a.txt")
	assert.Equal(t, http.StatusOK, a.do(nil, http.MethodGet, u, "", "", nil).status)
	assert.Equal(t, http.StatusNotFound, a.do(nil, http.MethodPut, u, "", "hello", nil).status, "it is for fetching only")
	assert.Equal(t, http.StatusNotFound, a.do(nil, http.MethodGet, u+"x", "", "", nil).status)
	r := a.do(nil, http.MethodPost, "/revoke", "application/x-www-form-urlencoded", "", nil)
	assert.NotEqual(t, http.StatusOK, r.status)
	grants, err := a.db.LiveGrants(tctx(t), a.o.user.ID, time.Now(), 10)
	require.NoError(t, err)
	require.Len(t, grants, 1)
	require.NoError(t, a.conn.Send(tctx(t), &agentproto.RevokeClient{ID: grants[0].ID}))
	require.Eventually(t, func() bool {
		return a.do(nil, http.MethodGet, u, "", "", nil).status == http.StatusNotFound
	}, 5*time.Second, 20*time.Millisecond)
}

// Access that ends while the machine still answers files_get gets no address: there was none to end.
//
// Validates: FR-236
func TestNoAddressIsMadeForAnAppWhoseAccessEndedMeanwhile(t *testing.T) {
	a := newFilesApp(t, otherCallback)
	a.files.Set("/a.txt", []byte("hello"))
	a.files.Describing(func() {
		grants, err := a.db.LiveGrants(tctx(t), a.o.user.ID, time.Now(), 10)
		if assert.NoError(t, err) && assert.Len(t, grants, 1) {
			_, err = a.db.DeleteGrant(tctx(t), a.o.user.ID, grants[0].ID)
			assert.NoError(t, err)
		}
	})
	r := a.get("/a.txt")
	assert.True(t, r.Result.IsError)
	assert.Empty(t, r.Result.Meta.Files.Downloads)
}

// Validates: FR-236
func TestOnlyTheMachineAskedCanTakeATransfer(t *testing.T) {
	a := newFilesApp(t, otherCallback)
	for _, method := range []string{http.MethodGet, http.MethodPost} {
		r := a.do(nil, method, agentproto.TransferPath+"someid", "", "", map[string]string{"Authorization": "Bearer x"})
		assert.Equal(t, http.StatusNotFound, r.status)
	}
	a.files.Set("/a.txt", []byte("hello"))
	a.do(nil, http.MethodGet, a.address("/a.txt"), "", "", nil)
	used := a.files.Transfers()[0]
	r := a.do(nil, http.MethodPost, agentproto.TransferPath+used.ID, "", "again", map[string]string{"Authorization": "Bearer " + used.Token})
	assert.Equal(t, http.StatusNotFound, r.status, "it works for one request")
}

// Validates: FR-237
func TestNoRecordHoldsAnAddressOrTheBytes(t *testing.T) {
	a := newFilesApp(t, otherCallback)
	const content = "content-marker-w8r4t"
	a.files.Set("/private-name.txt", []byte(content))
	u := a.address("/private-name.txt")
	require.Equal(t, content, a.do(nil, http.MethodGet, u, "", "", nil).body)
	file := []byte(content + "-up")
	params := putArgs("/up.txt", file, "")
	first := a.put(params, "")
	status, _ := a.send(first.Result.Meta.Files.Uploads[0], file)
	require.Equal(t, http.StatusNoContent, status)
	a.put(params, first.Result.RequestState)

	secrets := []string{
		content, u[strings.LastIndex(u, "/")+1:], first.Result.RequestState,
		first.Result.Meta.Files.Uploads[0]["url"].(string),
	}
	for _, tr := range a.files.Transfers() {
		secrets = append(secrets, tr.Token)
	}
	var trace strings.Builder
	for _, l := range a.traceLines(a.o.user.ID) {
		b, _ := json.Marshal(l)
		trace.Write(b)
	}
	assert.Contains(t, trace.String(), "/private-name.txt", "the account's own trace says which file")
	records := map[string]string{"the trace": trace.String(), "the relay's log": a.log.String()}
	found, _ := filepath.Glob(a.dbPath + "*")
	for _, p := range found {
		b, err := os.ReadFile(p)
		require.NoError(t, err)
		records[filepath.Base(p)] = string(b)
	}
	for name, record := range records {
		for _, s := range secrets {
			assert.NotContains(t, record, s, name)
		}
	}
	assert.Contains(t, a.log.String(), "file transfer")
	assert.NotContains(t, a.log.String(), "private-name", "the operator's log has sizes, not names")
}

// A transfer has its own connection: a call made while one runs is answered at once.
//
// Validates: FR-238
func TestACallIsNotDelayedByATransfer(t *testing.T) {
	a := newFilesApp(t, otherCallback)
	a.files.Set("/big", randomBytes(32<<20))
	req, err := http.NewRequestWithContext(tctx(t), http.MethodGet, a.address("/big"), nil)
	require.NoError(t, err)
	resp, err := http.DefaultClient.Do(req)
	require.NoError(t, err)
	defer func() { _ = resp.Body.Close() }()
	_, _ = io.ReadFull(resp.Body, make([]byte, 1024)) // begun, and then not read: the transfer waits
	a.files.Set("/small", []byte("x"))
	start := time.Now()
	require.False(t, a.get("/small").Result.IsError)
	assert.Less(t, time.Since(start), 2*time.Second)
	rest, err := io.Copy(io.Discard, resp.Body)
	require.NoError(t, err)
	assert.EqualValues(t, 32<<20-1024, rest)
}
