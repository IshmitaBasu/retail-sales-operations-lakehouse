CREATE TABLE IF NOT EXISTS n8n_workflow_errors (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    execution_id text,
    workflow_id text,
    workflow_name text,
    failed_at timestamptz NOT NULL DEFAULT now(),
    last_node text,
    error_summary text,
    payload jsonb NOT NULL DEFAULT '{}'::jsonb
);
CREATE INDEX IF NOT EXISTS n8n_workflow_errors_failed_at_idx ON n8n_workflow_errors(failed_at DESC);
