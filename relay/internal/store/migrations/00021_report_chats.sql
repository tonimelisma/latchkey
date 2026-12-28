-- Chats in which something went wrong while the Owner shares problem reports (FR-1470): when it began,
-- the chat's last call, and which calls it was, by tool and call id, until the report is filed. After that only
-- when the last report was filed, for 2 hours. chat is the chat's session, '' for an app that gives none.

-- +goose Up
CREATE TABLE report_chats (
    user_id TEXT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    chat    TEXT NOT NULL,
    client  TEXT NOT NULL,
    first   INTEGER,
    last    INTEGER NOT NULL,
    count   INTEGER NOT NULL DEFAULT 0,
    trouble TEXT NOT NULL DEFAULT '',
    filed   INTEGER,
    PRIMARY KEY (user_id, chat, client)
) STRICT;

-- +goose Down
DROP TABLE report_chats;
