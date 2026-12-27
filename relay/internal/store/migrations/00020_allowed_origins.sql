-- Which addresses may use the account's machines through /mcp (FR-185b): '' for any, or the AI services
-- the Owner picked and the addresses they typed, apart by commas (package origins).

-- +goose Up
ALTER TABLE users ADD COLUMN allowed_origins TEXT NOT NULL DEFAULT '';

-- +goose Down
ALTER TABLE users DROP COLUMN allowed_origins;
