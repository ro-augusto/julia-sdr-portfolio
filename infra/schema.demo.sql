BEGIN;
CREATE EXTENSION IF NOT EXISTS vector;
CREATE SCHEMA julia_demo;

CREATE TABLE julia_demo.conversations (
    id text PRIMARY KEY,
    owner text NOT NULL DEFAULT 'unassigned' CHECK (owner IN ('unassigned', 'ai', 'human')),
    opted_out boolean NOT NULL DEFAULT false,
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE julia_demo.inbox (
    provider text NOT NULL,
    event_id text NOT NULL,
    received_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (provider, event_id)
);

CREATE TABLE julia_demo.outbox (
    id text PRIMARY KEY,
    conversation_id text NOT NULL REFERENCES julia_demo.conversations(id),
    state text NOT NULL DEFAULT 'queued'
        CHECK (state IN ('queued', 'awaiting_device', 'delivered', 'needs_review')),
    provider_session text,
    provider_message_id text,
    CHECK ((provider_session IS NULL) = (provider_message_id IS NULL)),
    CHECK (state NOT IN ('awaiting_device', 'delivered') OR provider_message_id IS NOT NULL),
    UNIQUE (provider_session, provider_message_id)
);

CREATE TABLE julia_demo.catalog (
    id text PRIMARY KEY,
    description text NOT NULL,
    embedding vector(3)
);
COMMIT;
