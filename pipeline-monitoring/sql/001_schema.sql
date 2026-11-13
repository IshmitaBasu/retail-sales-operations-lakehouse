-- This script runs on first initialization of the PostgreSQL volume only.
CREATE TABLE pipeline_runs (
    run_id text PRIMARY KEY,
    environment text NOT NULL,
    started_at timestamptz NOT NULL,
    completed_at timestamptz,
    status text NOT NULL CHECK (status IN ('running', 'passed', 'failed', 'incomplete')),
    publication_status text NOT NULL DEFAULT 'blocked'
        CHECK (publication_status IN ('blocked', 'approved', 'published'))
);

CREATE TABLE incidents (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    fingerprint text NOT NULL,
    environment text NOT NULL,
    check_id text NOT NULL,
    resource_name text NOT NULL,
    category text NOT NULL,
    severity text NOT NULL,
    status text NOT NULL DEFAULT 'open'
        CHECK (status IN ('open', 'investigating', 'resolved')),
    owner text,
    first_seen_at timestamptz NOT NULL,
    last_seen_at timestamptz NOT NULL,
    resolved_at timestamptz,
    occurrence_count integer NOT NULL DEFAULT 1 CHECK (occurrence_count > 0),
    github_issue_url text,
    explanation text
);

-- Resolved incidents remain in history, while at most one active incident
-- exists per fingerprint even when multiple events arrive concurrently.
CREATE UNIQUE INDEX incidents_active_fingerprint_idx ON incidents (fingerprint)
    WHERE status IN ('open', 'investigating');

CREATE TABLE incident_events (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    incident_id bigint NOT NULL REFERENCES incidents(id),
    event_id text NOT NULL UNIQUE,
    run_id text NOT NULL,
    observed_at timestamptz NOT NULL,
    received_at timestamptz NOT NULL DEFAULT now(),
    result text NOT NULL CHECK (result IN ('failed', 'passed')),
    details jsonb NOT NULL DEFAULT '{}'::jsonb
);

CREATE TABLE notifications (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    incident_id bigint NOT NULL REFERENCES incidents(id),
    channel text NOT NULL,
    destination text NOT NULL,
    attempted_at timestamptz NOT NULL DEFAULT now(),
    outcome text NOT NULL CHECK (outcome IN ('sent', 'failed', 'suppressed')),
    error_message text
);
