package mcpserver

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"

	"github.com/modelcontextprotocol/go-sdk/jsonrpc"
	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/hub"
)

// Everything Latchkey knows of the MCP extension for tasks is in this file (ADR 0280;
// https://modelcontextprotocol.io/extensions/tasks/overview). The relay keeps no task: the machine that
// does the work has it, and its name is in the task's id.

// tasksExtension is its name in capabilities.
const tasksExtension = "io.modelcontextprotocol/tasks"

const (
	// taskDeadline bounds what the relay asks a machine about a task.
	taskDeadline = 15 * time.Second
	// How often the app is told to ask: often at first, since most commands that outlast their call end soon.
	pollSoon, pollLater, pollAway = 2 * time.Second, 10 * time.Second, 30 * time.Second
	soon                          = time.Minute
)

// taskResult is the extension's task, as the answer to a call ("task") and to tasks/get ("complete").
type taskResult struct {
	mcp.ResultBase
	ResultType     string              `json:"resultType"`
	TaskID         string              `json:"taskId"`
	Status         string              `json:"status"`
	StatusMessage  string              `json:"statusMessage,omitempty"`
	CreatedAt      time.Time           `json:"createdAt"`
	LastUpdatedAt  time.Time           `json:"lastUpdatedAt"`
	TTLMS          *int64              `json:"ttlMs"`
	PollIntervalMS int64               `json:"pollIntervalMs"`
	Result         *mcp.CallToolResult `json:"result,omitempty"`
}

// taskParams are the parameters of the three methods. No task of Latchkey's asks for input.
type taskParams struct {
	mcp.ParamsBase
	TaskID string `json:"taskId"`
}

// taskDone is the empty answer to tasks/cancel and tasks/update.
type taskDone struct {
	mcp.ResultBase
	ResultType string `json:"resultType"`
}

// turning is where a call that becomes a task leaves it, for the middleware to answer with.
type turning struct{ task *taskResult }

type turningKey struct{}

func taskOf(ctx context.Context) *turning {
	t, _ := ctx.Value(turningKey{}).(*turning)
	return t
}

func (t *turning) become(deviceID string, task *agentproto.Task) {
	t.task = taskResultOf(taskID(deviceID, task), task)
	t.task.ResultType = "task"
}

// taskID is what the app knows a task by: the machine that has it, when it began, and the machine's own id. So
// the relay finds the machine, and can answer for one that is away, without keeping anything.
func taskID(deviceID string, task *agentproto.Task) string {
	return deviceID + "." + strconv.FormatInt(task.CreatedAt.UnixMilli(), 36) + "." + task.ID
}

func splitTaskID(id string) (deviceID string, created time.Time, own string, ok bool) {
	parts := strings.Split(id, ".")
	if len(parts) != 3 || parts[0] == "" || parts[2] == "" {
		return "", time.Time{}, "", false
	}
	ms, err := strconv.ParseInt(parts[1], 36, 64)
	return parts[0], time.UnixMilli(ms).UTC(), parts[2], err == nil
}

func taskResultOf(id string, task *agentproto.Task) *taskResult {
	r := &taskResult{
		ResultType: "complete", TaskID: id, Status: task.Status, StatusMessage: task.Message,
		CreatedAt: task.CreatedAt.UTC(), LastUpdatedAt: task.UpdatedAt.UTC(), PollIntervalMS: pollLater.Milliseconds(),
	}
	if task.UpdatedAt.Sub(task.CreatedAt) < soon {
		r.PollIntervalMS = pollSoon.Milliseconds()
	}
	if !task.KeptUntil.IsZero() {
		ttl := task.KeptUntil.Sub(task.CreatedAt).Milliseconds()
		r.TTLMS = &ttl
	}
	return r
}

// declaresTasks says whether the request says its app takes tasks. An app says so with every request, and one
// that doesn't gets the plain answer (the extension's rule).
func declaresTasks(req *mcp.CallToolRequest) bool {
	if req.ProtocolVersion() < firstStatelessVersion {
		return false
	}
	caps := req.ClientCapabilities()
	if caps == nil {
		return false
	}
	_, ok := caps.Extensions[tasksExtension]
	return ok
}

// offerTasks lets the Owner's server answer calls with tasks, and what apps ask about them.
func (s *Server) offerTasks(srv *mcp.Server, userID string) {
	srv.AddReceivingMiddleware(func(next mcp.MethodHandler) mcp.MethodHandler {
		return func(ctx context.Context, method string, req mcp.Request) (mcp.Result, error) {
			call, ok := req.(*mcp.CallToolRequest)
			if !ok || !declaresTasks(call) {
				return next(ctx, method, req)
			}
			t := &turning{}
			res, err := next(context.WithValue(ctx, turningKey{}, t), method, req)
			if err == nil && t.task != nil {
				return t.task, nil
			}
			return res, err
		}
	})
	err := errors.Join(
		mcp.AddReceivingCustomMethod(srv, "tasks/get", func(ctx context.Context, _ *mcp.ServerSession, p *taskParams) (*taskResult, error) {
			return s.getTask(ctx, userID, p.TaskID)
		}),
		mcp.AddReceivingCustomMethod(srv, "tasks/cancel", func(ctx context.Context, _ *mcp.ServerSession, p *taskParams) (*taskDone, error) {
			_, res, err := s.askTask(ctx, userID, p.TaskID, agentproto.TaskCancelTool)
			if err == nil && res == nil {
				err = &jsonrpc.Error{Code: jsonrpc.CodeInternalError, Message: "The machine that does this can't be reached right now, so it wasn't stopped."}
			}
			if err != nil {
				return nil, err
			}
			s.opts.Logger.Info("task cancelled", "user", userID, "task", p.TaskID)
			return &taskDone{ResultType: "complete"}, nil
		}),
		mcp.AddReceivingCustomMethod(srv, "tasks/update", func(ctx context.Context, _ *mcp.ServerSession, p *taskParams) (*taskDone, error) {
			if _, err := s.getTask(ctx, userID, p.TaskID); err != nil {
				return nil, err
			}
			return &taskDone{ResultType: "complete"}, nil // no task asks for anything, so there is nothing to take
		}),
	)
	if err != nil {
		s.opts.Logger.Error("tasks not offered", "user", userID, "err", err)
	}
}

func unknownTask(id string) error {
	return &jsonrpc.Error{Code: jsonrpc.CodeInvalidParams, Message: fmt.Sprintf("unknown task %q", truncate(id, 200))}
}

// askTask asks the machine that has the task. No result and no error: it can't be reached right now.
func (s *Server) askTask(ctx context.Context, userID, id, tool string) (machine, *agentproto.Result, error) {
	deviceID, _, own, ok := splitTaskID(id)
	if !ok {
		return machine{}, nil, unknownTask(id)
	}
	for _, m := range s.machines(ctx, userID) { // only the Owner's own
		if m.Device.ID != deviceID {
			continue
		}
		args, err := json.Marshal(agentproto.TaskArgs{Task: own})
		if err != nil {
			return m, nil, err
		}
		if m.Online && !s.hub.KnowsTasks(deviceID) { // an older version took the place of the one that knew it
			return m, nil, unknownTask(id)
		}
		res, _, err := s.hub.CallWithID(ctx, deviceID, agentproto.NewCallID(), tool, args, taskDeadline, hub.CallOptions{})
		switch {
		case err != nil && ctx.Err() != nil:
			return m, nil, ctx.Err()
		case errors.Is(err, hub.ErrRevoked):
			return m, nil, unknownTask(id)
		case err != nil:
			s.opts.Logger.Info("a task's machine gave no answer", "user", userID, "device", deviceID, "task", id, "err", err)
			return m, nil, nil
		case res.Task == nil:
			s.opts.Logger.Info("a task is unknown to its machine", "user", userID, "device", deviceID, "task", id)
			return m, nil, unknownTask(id)
		}
		return m, res, nil
	}
	return machine{}, nil, unknownTask(id)
}

func (s *Server) getTask(ctx context.Context, userID, id string) (*taskResult, error) {
	m, res, err := s.askTask(ctx, userID, id, agentproto.TaskGetTool)
	if err != nil {
		return nil, err
	}
	if res == nil { // it may go on there all the same, so the app keeps asking
		_, created, _, _ := splitTaskID(id)
		return &taskResult{
			ResultType: "complete", TaskID: id, Status: agentproto.TaskWorking, CreatedAt: created, LastUpdatedAt: created,
			StatusMessage: offlineText(m, s.opts.Now()), PollIntervalMS: pollAway.Milliseconds(),
		}, nil
	}
	out := taskResultOf(id, res.Task)
	if res.Task.Status == agentproto.TaskWorking {
		if s.opts.Now().Sub(res.Task.CreatedAt) >= soon {
			out.PollIntervalMS = pollLater.Milliseconds()
		}
		return out, nil
	}
	if res.Task.Status == agentproto.TaskCompleted {
		out.Result = toResult(m.Device.Name, res)
		appendStatusLine(out.Result, statusLine(m.Device.Name, m.Device.Kind, m.State))
	}
	s.opts.Logger.Info("a task's end was read", "user", userID, "device", m.Device.ID, "task", id, "status", out.Status,
		"took_s", int(res.Task.UpdatedAt.Sub(res.Task.CreatedAt).Seconds()))
	return out, nil
}
