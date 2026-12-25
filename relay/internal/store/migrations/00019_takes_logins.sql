-- Which machines are browser containers that get the owner's sign-ins (FR-1722): asked for in the
-- pairing request, shown on the page where the owner approves it, and never changed afterwards. The
-- sign-ins themselves are never stored.

-- +goose Up
ALTER TABLE devices ADD COLUMN takes_logins INTEGER NOT NULL DEFAULT 0;
ALTER TABLE device_pairings ADD COLUMN takes_logins INTEGER NOT NULL DEFAULT 0;

-- +goose Down
ALTER TABLE device_pairings DROP COLUMN takes_logins;
ALTER TABLE devices DROP COLUMN takes_logins;
