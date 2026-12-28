package store_test

import (
	"fmt"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// What goes wrong while a report is being built is still reported, with what it was, and rows don't stay for good.
// Validates: FR-1470
func TestTroubleDuringAReportWaitsForTheNext(t *testing.T) {
	s, ctx := open(t), t.Context()
	u, err := s.CreateUser(ctx, "sam@example.com", time.Now())
	require.NoError(t, err)
	at := time.Now()
	trouble := func(after time.Duration, line string) {
		require.NoError(t, s.ChatTrouble(ctx, u.ID, "c", "app", at.Add(after), line))
	}
	trouble(0, "one")
	trouble(time.Second, "two")
	due, err := s.ChatsToReport(ctx, at.Add(time.Hour), 10*time.Minute, 2*time.Hour)
	require.NoError(t, err)
	require.Len(t, due, 1)
	assert.Equal(t, "one\ntwo\n", due[0].Trouble)
	trouble(time.Hour, "three")
	require.NoError(t, s.ChatReported(ctx, due[0], at.Add(time.Hour)))

	due, err = s.ChatsToReport(ctx, at.Add(2*time.Hour), 10*time.Minute, 2*time.Hour)
	require.NoError(t, err)
	assert.Empty(t, due, "2 hours after the last report at the earliest")
	due, err = s.ChatsToReport(ctx, at.Add(3*time.Hour), 10*time.Minute, 2*time.Hour)
	require.NoError(t, err)
	require.Len(t, due, 1)
	assert.Equal(t, 1, due[0].Count)
	assert.Equal(t, "three\n", due[0].Trouble, "not what was reported already")

	require.NoError(t, s.ChatReported(ctx, due[0], at.Add(3*time.Hour)))
	require.NoError(t, s.ForgetReportChats(ctx, at.Add(3*time.Hour), at))
	trouble(4*time.Hour, "four")
	due, err = s.ChatsToReport(ctx, at.Add(5*time.Hour), 10*time.Minute, 2*time.Hour)
	require.NoError(t, err)
	require.Len(t, due, 1, "its row was forgotten, so nothing holds the next one back")
}

// Validates: FR-1470
func TestNoAccountHoldsUpTheReportsOfAnother(t *testing.T) {
	s, ctx := open(t), t.Context()
	at := time.Now()
	many, err := s.CreateUser(ctx, "sam@example.com", at)
	require.NoError(t, err)
	one, err := s.CreateUser(ctx, "ann@example.com", at)
	require.NoError(t, err)
	for i := range 60 {
		require.NoError(t, s.ChatTrouble(ctx, many.ID, fmt.Sprint(i), "app", at.Add(time.Duration(i)*time.Second), "x"))
	}
	require.NoError(t, s.ChatTrouble(ctx, one.ID, "c", "app", at.Add(5*time.Minute), "x"))
	due, err := s.ChatsToReport(ctx, at.Add(time.Hour), 10*time.Minute, 2*time.Hour)
	require.NoError(t, err)
	require.Len(t, due, 2)
	assert.Equal(t, "0", due[0].Chat, "the oldest of each")
	assert.Equal(t, one.ID, due[1].UserID)
	n := 0
	for ; ; n++ {
		due, err = s.ChatsToReport(ctx, at.Add(time.Hour), 10*time.Minute, 2*time.Hour)
		require.NoError(t, err)
		if len(due) == 0 {
			break
		}
		for _, c := range due {
			require.NoError(t, s.ChatReported(ctx, c, at.Add(time.Hour)))
		}
	}
	assert.Equal(t, 50, n, "no more than 50 chats of an account wait")
}
