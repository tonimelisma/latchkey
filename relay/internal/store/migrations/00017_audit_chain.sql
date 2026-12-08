-- Each machine's audit rows form a hash chain (FR-022c, ADR 0236): a row is chained when its call
-- ends, with its place (seq, from 1) and SHA-256 hash over the previous row's hash and its own
-- fields (agentproto.AuditHash). A row with seq NULL is a call still running; the relay closes
-- and chains such rows at its next start, which also chains the rows from before this migration.
-- chain is the machine's device id, or 'user:' and the account's id for a row without a machine.

-- +goose Up
ALTER TABLE audit_log ADD COLUMN chain TEXT;
ALTER TABLE audit_log ADD COLUMN seq INTEGER;
ALTER TABLE audit_log ADD COLUMN hash BLOB;
CREATE UNIQUE INDEX audit_log_chain_seq ON audit_log (chain, seq) WHERE seq IS NOT NULL;
CREATE INDEX audit_log_unchained ON audit_log (id) WHERE seq IS NULL;

-- +goose Down
DROP INDEX audit_log_unchained;
DROP INDEX audit_log_chain_seq;
ALTER TABLE audit_log DROP COLUMN hash;
ALTER TABLE audit_log DROP COLUMN seq;
ALTER TABLE audit_log DROP COLUMN chain;
