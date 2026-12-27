package store_test

import (
	"context"
	"database/sql"
	"path/filepath"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/internal/store"
)

// While one write takes 15 seconds, another that gives up after 5 ("database is locked") loses
// a call's audit row.
//
// Validates: FR-022f
func TestAWriteWaitsForASlowOne(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	path := filepath.Join(t.TempDir(), "relay.db")
	st, err := store.Open(ctx, path)
	require.NoError(t, err)
	t.Cleanup(func() { _ = st.Close() })

	other, err := sql.Open("sqlite", "file:"+path)
	require.NoError(t, err)
	t.Cleanup(func() { _ = other.Close() })
	slow, err := other.Conn(ctx)
	require.NoError(t, err)
	_, err = slow.ExecContext(ctx, "BEGIN IMMEDIATE")
	require.NoError(t, err)
	go func() {
		time.Sleep(6 * time.Second)
		_, _ = slow.ExecContext(ctx, "ROLLBACK")
		_ = slow.Close()
	}()
	_, err = st.CreateUser(ctx, "owner@example.com", time.Now())
	require.NoError(t, err)
}
