package mcpserver

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"runtime/debug"
	"strings"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/store"
)

// Problem reports the relay files by itself while the Owner shares them (FR-1470 to FR-1473), so that what
// went wrong is reported whether or not the AI thinks of it.
const (
	// reportQuiet is how long a chat has made no call before its report is filed, so that the report holds how it went on.
	reportQuiet = 10 * time.Minute
	// reportLongest is how long a report waits at most for a chat that goes on, and the least time between two of one chat.
	reportLongest = 2 * time.Hour

	// maxTranscript is the longest account of its own chat a client can send with a report.
	maxTranscript = 300_000
)

// noteCall notes how a call of a machine's tool ended, for the report the relay files by itself. A machine that is
// offline is no trouble of Latchkey's, nor is a call that a person stopped. When something went wrong, the answer asks a client that can for its side.
func (s *Server) noteCall(ctx context.Context, userID, session, client, callID, tool, outcome string, result *mcp.CallToolResult, trouble string, stopped bool) {
	ctx = context.WithoutCancel(ctx)
	at, what := s.opts.Now().UTC(), ""
	switch {
	case outcome == store.OutcomeOffline, stopped:
	case outcome == store.OutcomeTimeout:
		what = "no answer in time"
	case result.IsError:
		what = "an error"
	case trouble == agentproto.TroubleNothingChanged:
		what = "a click that changed nothing"
	}
	var err error
	if what == "" {
		err = s.store.ChatCalled(ctx, userID, session, client, at)
	} else {
		if result.Meta == nil {
			result.Meta = mcp.Meta{}
		}
		result.Meta[agentproto.ReportMetaKey] = agentproto.ReportWanted
		err = s.store.ChatTrouble(ctx, userID, session, client, at, fmt.Sprintf("%s %s: %s (%s)", at.Format(time.RFC3339), tool, what, callID))
	}
	if err != nil {
		s.opts.Logger.Error("note a call for a problem report", "user", userID, "call", callID, "err", err)
	}
}

// fileDueReports files a report for each chat in which something went wrong and that is quiet now.
func (s *Server) fileDueReports(ctx context.Context) {
	now := s.opts.Now()
	due, err := s.store.ChatsToReport(ctx, now, reportQuiet, reportLongest)
	if err != nil {
		s.opts.Logger.Error("read chats to report", "err", err)
		return
	}
	for _, c := range due {
		if ctx.Err() != nil {
			return
		}
		s.fileReportOf(ctx, c, now)
	}
	if err := s.store.ForgetReportChats(ctx, now.Add(-reportLongest), now.Add(-chatLookBack)); err != nil {
		s.opts.Logger.Error("forget reported chats", "err", err)
	}
}

func (s *Server) fileReportOf(ctx context.Context, c store.ReportChat, now time.Time) {
	filed := true
	defer func() {
		if p := recover(); p != nil { // reported as filed, or the same chat would stop the relay each minute
			s.opts.Logger.Error("filing a report by itself failed", "user", c.UserID, "panic", p, "stack", string(debug.Stack()))
		}
		if !filed {
			return // the next minute
		}
		if err := s.store.ChatReported(ctx, c, now); err != nil {
			s.opts.Logger.Error("note a filed report", "user", c.UserID, "err", err)
		}
	}()
	ms := s.machines(ctx, c.UserID)
	if !s.sharing(ms) {
		return
	}
	if !s.reportRate.Allow(c.UserID) {
		filed = false
		return
	}
	r := s.report(c.UserID, ms, nil, automaticSummary(c), "What went wrong, the first 20:\n"+c.Trouble, truncate(c.Client, agentproto.MaxFeedbackName), now)
	r.ID, r.Automatic = agentproto.NewFeedbackID(), true
	filed = s.queueReport(ctx, c.UserID, c.Chat, c.Client, nil, ms, nil, r, now) == nil // it logs why not
}

func automaticSummary(c store.ReportChat) string {
	first, _, _ := strings.Cut(c.Trouble, "\n")
	if _, said, ok := strings.Cut(first, " "); ok {
		first, _, _ = strings.Cut(said, " (")
	}
	if c.Count <= 1 {
		return "Filed by Latchkey itself: " + first
	}
	return fmt.Sprintf("Filed by Latchkey itself: %d calls of a chat went wrong, the first %s", c.Count, first)
}

// transcriptOf is the client's own account of the chat, which it may send with the feedback tool (FR-1473), and
// what to say of one that is too long.
func transcriptOf(req *mcp.CallToolRequest) (transcript json.RawMessage, leftOut string) {
	v, ok := req.Params.Meta[agentproto.TranscriptMetaKey]
	if !ok || v == nil {
		return nil, ""
	}
	b, err := json.Marshal(v)
	if err != nil || len(b) > maxTranscript {
		return nil, fmt.Sprintf("the AI app's side of the chat: longer than %d bytes", maxTranscript)
	}
	return b, ""
}

// chatID names a chat in reports, so that those of one chat are seen to be: a hash, never the app's or the connector's own id.
func chatID(session string) string {
	if session == "" {
		return ""
	}
	if id, ok := strings.CutPrefix(session, namedChatPrefix); ok {
		return id
	}
	sum := sha256.Sum256([]byte(session))
	return hex.EncodeToString(sum[:12])
}
