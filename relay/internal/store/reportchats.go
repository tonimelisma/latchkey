package store

import (
	"context"
	"database/sql"
	"errors"
	"time"
	"unicode/utf8"
)

// ReportChat is a chat with something to report by itself (FR-1470).
type ReportChat struct {
	UserID, Chat, Client string
	First, Last          time.Time
	Count                int
	Trouble              string // a line for each of the first maxTrouble calls: time, tool, what, call id
}

const (
	maxTrouble     = 20 // calls a chat's row names; Count has them all
	maxReportChats = 50 // chats of one account that can wait: a client chooses their names
)

// ChatTrouble notes that something went wrong in a chat.
func (s *Store) ChatTrouble(ctx context.Context, userID, chat, client string, at time.Time, line string) error {
	_, err := s.db.ExecContext(ctx, `INSERT INTO report_chats (user_id, chat, client, first, last, count, trouble) SELECT ?, ?, ?, ?, ?, 1, ?
		WHERE (SELECT COUNT(*) FROM report_chats WHERE user_id = ? AND NOT (chat = ? AND client = ?)) < ?
		ON CONFLICT (user_id, chat, client) DO UPDATE SET first = COALESCE(first, excluded.first), last = excluded.last, count = count + 1,
		trouble = CASE WHEN count < ? THEN trouble || excluded.trouble ELSE trouble END`,
		userID, chat, client, toMS(at), toMS(at), line+"\n", userID, chat, client, maxReportChats, maxTrouble)
	return mapErr(err)
}

// ChatCalled notes that a chat goes on, so its report waits.
func (s *Store) ChatCalled(ctx context.Context, userID, chat, client string, at time.Time) error {
	_, err := s.db.ExecContext(ctx, `UPDATE report_chats SET last = ? WHERE user_id = ? AND chat = ? AND client = ? AND first IS NOT NULL`,
		toMS(at), userID, chat, client)
	return err
}

// ChatsToReport gives the chats whose report is due: quiet for that long since the last call, or longest after
// what went wrong first; and longest after the chat's last report. One of each account at a time, so that none
// holds up the others.
func (s *Store) ChatsToReport(ctx context.Context, now time.Time, quiet, longest time.Duration) ([]ReportChat, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT user_id, chat, client, MIN(first), last, count, trouble FROM report_chats
		WHERE first IS NOT NULL AND (last <= ? OR first <= ?) AND (filed IS NULL OR filed <= ?) GROUP BY user_id ORDER BY first`,
		toMS(now.Add(-quiet)), toMS(now.Add(-longest)), toMS(now.Add(-longest)))
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var out []ReportChat
	for rows.Next() {
		var c ReportChat
		var first, last sql.NullInt64
		if err := rows.Scan(&c.UserID, &c.Chat, &c.Client, &first, &last, &c.Count, &c.Trouble); err != nil {
			return nil, err
		}
		c.First, c.Last = fromMS(first), fromMS(last)
		out = append(out, c)
	}
	return out, rows.Err()
}

// ChatReported notes that a chat's report was filed, with what c had. What went wrong since then stays for the next.
func (s *Store) ChatReported(ctx context.Context, c ReportChat, at time.Time) error {
	_, err := s.db.ExecContext(ctx, `UPDATE report_chats SET filed = ?, first = CASE WHEN count > ? THEN last END,
		trouble = substr(trouble, ?), count = MAX(count - ?, 0) WHERE user_id = ? AND chat = ? AND client = ?`,
		toMS(at), c.Count, utf8.RuneCountInString(c.Trouble)+1, c.Count, c.UserID, c.Chat, c.Client)
	return err
}

// ForgetReportChats drops what needs no more keeping: a filed chat's row after since, and one never filed after a day.
func (s *Store) ForgetReportChats(ctx context.Context, filedBefore, firstBefore time.Time) error {
	_, err := s.db.ExecContext(ctx, `DELETE FROM report_chats WHERE (first IS NULL AND filed <= ?) OR first <= ?`,
		toMS(filedBefore), toMS(firstBefore))
	return err
}

// ReportChat is what waits to be reported of a chat, with a Count of 0 when nothing does.
func (s *Store) ReportChat(ctx context.Context, userID, chat, client string) (ReportChat, error) {
	c := ReportChat{UserID: userID, Chat: chat, Client: client}
	err := s.db.QueryRowContext(ctx, `SELECT count, trouble FROM report_chats WHERE user_id = ? AND chat = ? AND client = ?`,
		userID, chat, client).Scan(&c.Count, &c.Trouble)
	if errors.Is(err, sql.ErrNoRows) {
		err = nil
	}
	return c, err
}
