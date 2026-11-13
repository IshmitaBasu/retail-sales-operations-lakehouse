-- Local, rule-based triage and a durable queue for a later notification sender.
-- Applying this migration does not send any messages or call an LLM.
CREATE TABLE IF NOT EXISTS alert_queue (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    incident_id bigint NOT NULL REFERENCES incidents(id),
    channel text NOT NULL,
    status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'sending', 'sent', 'failed')),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (incident_id, channel)
);

CREATE OR REPLACE FUNCTION prepare_incident_triage() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.owner := COALESCE(NEW.owner, 'data-team');
    NEW.explanation := CASE NEW.category
        WHEN 'duplicate' THEN 'Possible cause: a batch may have been loaded more than once, or the key may not be unique at the expected grain. Check duplicate keys and recent ingestion history.'
        WHEN 'missing_value' THEN 'Possible cause: a required field was omitted or transformed to null. Check the source schema and recent ingestion or transformation changes.'
        WHEN 'relationship' THEN 'Possible cause: a referenced record is missing or arrived late. Compare orphaned keys with the upstream source and its load time.'
        WHEN 'freshness' THEN 'Possible cause: the upstream load is late or stopped. Check the latest load timestamp, schedule and ingestion status.'
        WHEN 'schema_change' THEN 'Possible cause: an expected source column was removed or renamed. Compare the source schema with the model contract and inspect local dbt logs.'
        WHEN 'pipeline_execution' THEN 'The dbt run did not produce a usable results artifact. Check dbt startup, authentication, connection and local logs.'
        WHEN 'execution_error' THEN 'The check or model could not execute. Inspect the sanitized error category and local dbt logs for schema, permissions or connectivity changes.'
        ELSE 'A data quality check failed. Review the named check, its expected business rule and recent upstream changes.'
    END;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS incident_prepare_triage ON incidents;
CREATE TRIGGER incident_prepare_triage BEFORE INSERT ON incidents
FOR EACH ROW EXECUTE FUNCTION prepare_incident_triage();

CREATE OR REPLACE FUNCTION queue_incident_alert() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    -- Integration tests must never create external alerts. Existing historical
    -- incidents are not backfilled; only newly created real incidents queue.
    IF NEW.environment NOT LIKE 'workflow-test-%' THEN
        INSERT INTO alert_queue (incident_id, channel) VALUES
            (NEW.id, 'github_issue'), (NEW.id, 'email')
        ON CONFLICT (incident_id, channel) DO NOTHING;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS incident_queue_alert ON incidents;
CREATE TRIGGER incident_queue_alert AFTER INSERT ON incidents
FOR EACH ROW EXECUTE FUNCTION queue_incident_alert();
