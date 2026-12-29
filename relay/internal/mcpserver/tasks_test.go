package mcpserver_test

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/store"
	"github.com/tonimelisma/latchkey/relay/internal/testagent"
)

const takesTasks = `{"extensions":{"io.modelcontextprotocol/tasks":{}}}`

// ask sends one stateless request as an app with the given capabilities, and gives the result and the error's code.
func (e *env) ask(user, caps, method, name string, params map[string]any) (result map[string]any, code int) {
	e.t.Helper()
	params["_meta"] = map[string]any{
		"io.modelcontextprotocol/protocolVersion":    stateless,
		"io.modelcontextprotocol/clientInfo":         map[string]string{"name": "test-app", "version": "1"},
		"io.modelcontextprotocol/clientCapabilities": json.RawMessage(caps),
	}
	body, err := json.Marshal(map[string]any{"jsonrpc": "2.0", "id": 1, "method": method, "params": params})
	require.NoError(e.t, err)
	req, err := http.NewRequestWithContext(ctx(e.t), http.MethodPost, e.srv.URL+"/mcp", strings.NewReader(string(body)))
	require.NoError(e.t, err)
	for k, v := range map[string]string{
		"Authorization": "Bearer token-" + user, "Content-Type": "application/json", "Accept": "application/json, text/event-stream",
		"MCP-Protocol-Version": stateless, "Mcp-Method": method, "Mcp-Name": name,
	} {
		if v != "" {
			req.Header.Set(k, v)
		}
	}
	resp, err := http.DefaultClient.Do(req)
	require.NoError(e.t, err)
	defer func() { _ = resp.Body.Close() }()
	all, err := io.ReadAll(resp.Body)
	require.NoError(e.t, err)
	text := string(all)
	if i := strings.LastIndex(text, "data: "); i >= 0 {
		text = strings.TrimSpace(text[i+len("data: "):])
	}
	var answer struct {
		Result map[string]any `json:"result"`
		Error  *struct {
			Code int `json:"code"`
		} `json:"error"`
	}
	require.NoError(e.t, json.Unmarshal([]byte(text), &answer), "%s", all)
	if answer.Error != nil {
		return nil, answer.Error.Code
	}
	return answer.Result, 0
}

// longWork is a server whose shell_run goes on as a task until it is ended.
type longWork struct {
	mu    sync.Mutex
	task  agentproto.Task
	calls []string // tools called
	asked []bool   // whether each shell_run could become a task
}

func (w *longWork) answer(_ context.Context, call *agentproto.Call) *agentproto.Result {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.calls = append(w.calls, call.Tool)
	say := func(text string) json.RawMessage {
		c, _ := json.Marshal([]map[string]string{{"type": "text", "text": text}})
		return c
	}
	task := w.task
	switch call.Tool {
	case agentproto.TaskGetTool, agentproto.TaskCancelTool:
		var args agentproto.TaskArgs
		_ = json.Unmarshal(call.Arguments, &args)
		if args.Task != w.task.ID {
			return &agentproto.Result{ID: call.ID, Content: say("No task"), IsError: true}
		}
		if call.Tool == agentproto.TaskCancelTool {
			w.end(agentproto.TaskCancelled)
		} else if task.Status == agentproto.TaskCompleted {
			return &agentproto.Result{ID: call.ID, Content: say("exit status 3"), IsError: true, Task: &task}
		}
		return &agentproto.Result{ID: call.ID, Content: json.RawMessage(`[]`), Task: &task}
	}
	w.asked = append(w.asked, call.Task)
	if !call.Task {
		return &agentproto.Result{ID: call.ID, Content: say("still running as job j2")}
	}
	return &agentproto.Result{ID: call.ID, Content: json.RawMessage(`[]`), Task: &task}
}

func (w *longWork) end(status string) {
	w.task.Status, w.task.UpdatedAt = status, w.task.CreatedAt.Add(90*time.Second)
	w.task.KeptUntil = w.task.UpdatedAt.Add(24 * time.Hour)
}

func withLongWork(t *testing.T, features ...string) (*env, *longWork, store.Device, *testagent.Conn) {
	t.Helper()
	e := setup(t)
	a, d := e.pairLinux("buildbox")
	now := time.Now().UTC().Truncate(time.Millisecond)
	w := &longWork{task: agentproto.Task{
		ID: "tABC", Status: agentproto.TaskWorking, Message: "The command goes on as job j2.", CreatedAt: now, UpdatedAt: now,
	}}
	a.Features, a.Handler = features, w.answer
	a.Tools = append(a.Tools, objectTool("shell_run"))
	c := dialAgent(t, e, a)
	require.Eventually(t, func() bool {
		return slices.Contains(toolNames(t, e.client(stateless, nil)), "shell_run")
	}, 5*time.Second, 20*time.Millisecond)
	return e, w, d, c
}

// Work that outlasts its call is a task for an app that takes tasks: it hears of the end without the AI asking.
// Validates: FR-1070, FR-1071, FR-1072
func TestLongWorkIsATaskForAnAppThatTakesTasks(t *testing.T) {
	e, w, d, c := withLongWork(t, agentproto.FeatureTasks)
	run := func(caps string) map[string]any {
		r, code := e.ask(e.user.ID, caps, "tools/call", "shell_run", map[string]any{"name": "shell_run", "arguments": map[string]any{}})
		require.Zero(t, code)
		return r
	}
	made := run(takesTasks)
	assert.Equal(t, "task", made["resultType"])
	assert.Equal(t, "working", made["status"])
	assert.Equal(t, "The command goes on as job j2.", made["statusMessage"])
	assert.Contains(t, made, "ttlMs")
	assert.Nil(t, made["ttlMs"], "it is kept for as long as it runs")
	assert.NotContains(t, made, "content")
	id := made["taskId"].(string)
	assert.LessOrEqual(t, len(id), 128, "Claude Code's limit")
	assert.True(t, strings.HasPrefix(id, d.ID+"."))

	plain := run(`{}`)
	assert.NotEqual(t, "task", plain["resultType"], "an app that doesn't say so gets no task")
	assert.Contains(t, mustJSON(t, plain), "still running as job j2")
	assert.Equal(t, []bool{true, false}, w.asked)

	get := func() (map[string]any, int) {
		return e.ask(e.user.ID, takesTasks, "tasks/get", "", map[string]any{"taskId": id})
	}
	now, code := get()
	require.Zero(t, code)
	assert.Equal(t, "complete", now["resultType"])
	assert.Equal(t, "working", now["status"])
	assert.NotContains(t, now, "result")

	// Another account's app is told nothing of it.
	other, err := e.store.CreateUser(ctx(t), "other@example.com", time.Now())
	require.NoError(t, err)
	_, code = e.ask(other.ID, takesTasks, "tasks/get", "", map[string]any{"taskId": id})
	assert.Equal(t, -32602, code)
	for _, wrong := range []string{"", "x", id + "x", d.ID + ".!.tABC", d.ID + "..tABC"} {
		_, code = e.ask(e.user.ID, takesTasks, "tasks/get", "", map[string]any{"taskId": wrong})
		assert.Equal(t, -32602, code, wrong)
	}
	_, code = e.ask(e.user.ID, takesTasks, "tasks/update", "", map[string]any{"taskId": id, "inputResponses": map[string]any{}})
	assert.Zero(t, code)

	w.mu.Lock()
	w.end(agentproto.TaskCompleted)
	w.mu.Unlock()
	done, code := get()
	require.Zero(t, code)
	assert.Equal(t, "completed", done["status"], "a command that failed is a completed task whose result says so")
	assert.InDelta(t, (24*time.Hour + 90*time.Second).Milliseconds(), done["ttlMs"], 1)
	result := done["result"].(map[string]any)
	assert.Equal(t, true, result["isError"])
	assert.Contains(t, mustJSON(t, result), "exit status 3")
	assert.Contains(t, mustJSON(t, result), "buildbox", "with the machine's state, as in every answer")

	// Away, it may still go on, so the app goes on asking.
	require.NoError(t, c.Close())
	require.Eventually(t, func() bool { return !e.hub.Online(d.ID) }, 5*time.Second, 10*time.Millisecond)
	away, code := get()
	require.Zero(t, code)
	assert.Equal(t, "working", away["status"])
	assert.Contains(t, away["statusMessage"], "buildbox is offline")
	assert.Equal(t, made["createdAt"], away["createdAt"])
}

// Validates: FR-1072
func TestATaskIsStoppedOnItsMachine(t *testing.T) {
	e, w, _, _ := withLongWork(t, agentproto.FeatureTasks)
	made, code := e.ask(e.user.ID, takesTasks, "tools/call", "shell_run", map[string]any{"name": "shell_run", "arguments": map[string]any{}})
	require.Zero(t, code)
	_, code = e.ask(e.user.ID, takesTasks, "tasks/cancel", "", map[string]any{"taskId": made["taskId"]})
	require.Zero(t, code)
	now, code := e.ask(e.user.ID, takesTasks, "tasks/get", "", map[string]any{"taskId": made["taskId"]})
	require.Zero(t, code)
	assert.Equal(t, "cancelled", now["status"])
	assert.Equal(t, []string{"shell_run", agentproto.TaskCancelTool, agentproto.TaskGetTool}, w.calls)
	// What an app asks about its tasks is no call of the AI's: neither the relay's record nor the machine's has it.
	rows, err := e.store.AuditForUser(ctx(t), e.user.ID, 10)
	require.NoError(t, err)
	assert.Len(t, rows, 1)
}

// A machine that doesn't know tasks (a Mac, an older server) is never asked for one.
// Validates: FR-1070
func TestAMachineThatDoesntKnowTasksGivesThePlainAnswer(t *testing.T) {
	e, w, _, _ := withLongWork(t)
	r, code := e.ask(e.user.ID, takesTasks, "tools/call", "shell_run", map[string]any{"name": "shell_run", "arguments": map[string]any{}})
	require.Zero(t, code)
	assert.Contains(t, mustJSON(t, r), "still running as job j2")
	assert.Equal(t, []bool{false}, w.asked)
}

func mustJSON(t *testing.T, v any) string {
	t.Helper()
	b, err := json.Marshal(v)
	require.NoError(t, err)
	return string(b)
}
