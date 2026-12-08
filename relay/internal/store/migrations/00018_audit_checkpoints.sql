-- The last checkpoint each machine made after an audit check (FR-634b, issue #72): the relay's
-- row it verified (relay_seq, relay_hash) and its own log's newest entry (agent_seq, agent_hash),
-- with both clocks. The relay gives it back in every later audit page, so the machine can check
-- that neither log changed behind it. One row per machine, replaced at each checkpoint; deleted
-- with the machine.

-- +goose Up
CREATE TABLE audit_checkpoints (
    device_id  TEXT PRIMARY KEY REFERENCES devices (id) ON DELETE CASCADE,
    relay_seq  INTEGER NOT NULL,
    relay_hash BLOB,
    agent_seq  INTEGER NOT NULL,
    agent_hash BLOB,
    agent_at   INTEGER NOT NULL,
    relay_at   INTEGER NOT NULL
) STRICT;

-- +goose Down
DROP TABLE audit_checkpoints;
