package agentproto

import "time"

// Tasks (docs/design/contracts/agent-protocol.md, "Tasks"; ADR 0280): work that outlasts its call.
// The machine keeps the work and its result; the relay only passes on what an app asks about it, by
// ordinary calls of tools no machine may list, as for a part of a report.
const (
	// FeatureTasks in Hello.Features says the machine answers a call that allows it (Call.Task) with a
	// task, and the two tools below.
	FeatureTasks = "tasks"
	// TaskGetTool asks for a task as it is now, and TaskCancelTool asks to stop it; reserved (SoundTools).
	TaskGetTool    = "latchkey_task_get"
	TaskCancelTool = "latchkey_task_cancel"
)

// States of a task (Task.Status), named as in the MCP extension.
const (
	TaskWorking   = "working"
	TaskCompleted = "completed"
	TaskCancelled = "cancelled"
)

// TaskArgs are the arguments of both tools.
type TaskArgs struct {
	Task string `json:"task"`
}

// Task is work that goes on after the answer to its call, or that has ended. The result that holds it
// has, once it is completed, the content the call would have had. A machine that doesn't know the task
// it is asked about answers with an error result without one.
type Task struct {
	ID     string `json:"id"`
	Status string `json:"status"`
	// Message says in a few words how it stands, for the AI or the person.
	Message   string    `json:"message,omitempty"`
	CreatedAt time.Time `json:"created_at"`
	UpdatedAt time.Time `json:"updated_at"`
	// KeptUntil is when the machine forgets it; zero while it works.
	KeptUntil time.Time `json:"kept_until,omitzero"`
}
