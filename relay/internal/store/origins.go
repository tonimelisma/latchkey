package store

import "context"

// AllowedOrigins is the account's stored setting of who may connect (package origins); "" is any.
func (s *Store) AllowedOrigins(ctx context.Context, userID string) (string, error) {
	var v string
	err := s.db.QueryRowContext(ctx, `SELECT allowed_origins FROM users WHERE id = ? AND deleted_at IS NULL`, userID).Scan(&v)
	return v, mapErr(err)
}

// SetAllowedOrigins stores it.
func (s *Store) SetAllowedOrigins(ctx context.Context, userID, v string) error {
	_, err := s.db.ExecContext(ctx, `UPDATE users SET allowed_origins = ? WHERE id = ?`, v, userID)
	return mapErr(err)
}

// EveryAllowedOrigins lists the settings that limit, for knowing which services' lists are in use.
func (s *Store) EveryAllowedOrigins(ctx context.Context) ([]string, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT DISTINCT allowed_origins FROM users WHERE allowed_origins != '' AND deleted_at IS NULL`)
	if err != nil {
		return nil, mapErr(err)
	}
	defer func() { _ = rows.Close() }()
	var out []string
	for rows.Next() {
		var v string
		if err := rows.Scan(&v); err != nil {
			return nil, mapErr(err)
		}
		out = append(out, v)
	}
	return out, mapErr(rows.Err())
}
