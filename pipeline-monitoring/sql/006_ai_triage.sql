-- AI guidance is supplemental; the original rule-based explanation remains.
ALTER TABLE incidents ADD COLUMN IF NOT EXISTS ai_guidance jsonb;
CREATE TABLE IF NOT EXISTS ai_triage_queue (
    incident_id bigint PRIMARY KEY REFERENCES incidents(id),
    status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','processing','completed','failed','cancelled')),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION queue_ai_triage() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM alert_settings WHERE name = 'ai_enabled' AND value = 'true')
       AND NEW.environment NOT LIKE 'workflow-test-%'
       AND NEW.category IN ('duplicate','missing_value','relationship','freshness','schema_change','pipeline_execution','execution_error','data_quality')
       AND NEW.check_id ~ '^[A-Za-z0-9_.-]{1,250}$' THEN
        INSERT INTO ai_triage_queue (incident_id) VALUES (NEW.id) ON CONFLICT DO NOTHING;
    END IF;
    RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS incident_queue_ai ON incidents;
CREATE TRIGGER incident_queue_ai AFTER INSERT ON incidents FOR EACH ROW EXECUTE FUNCTION queue_ai_triage();

CREATE OR REPLACE FUNCTION claim_ai_triage()
RETURNS TABLE(incident_id bigint, category text, check_id text) LANGUAGE plpgsql AS $$
BEGIN
    UPDATE ai_triage_queue q SET status = 'cancelled', updated_at = now()
      FROM incidents i WHERE i.id = q.incident_id AND i.status = 'resolved' AND q.status = 'pending';
    RETURN QUERY
    WITH candidate AS (
        SELECT q.incident_id FROM ai_triage_queue q JOIN incidents i ON i.id = q.incident_id
        WHERE q.status = 'pending' AND i.status <> 'resolved'
        ORDER BY q.created_at, q.incident_id FOR UPDATE OF q SKIP LOCKED LIMIT 1
    ), claimed AS (
        UPDATE ai_triage_queue q SET status = 'processing', updated_at = now()
        FROM candidate c WHERE q.incident_id = c.incident_id RETURNING q.incident_id
    )
    SELECT i.id, i.category, i.check_id FROM claimed c JOIN incidents i ON i.id = c.incident_id;
END;
$$;

CREATE OR REPLACE FUNCTION finish_ai_triage(target_id bigint, guidance jsonb)
RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
    IF guidance IS NOT NULL AND (
        jsonb_typeof(guidance) IS DISTINCT FROM 'object'
        OR jsonb_typeof(guidance->'possible_cause') IS DISTINCT FROM 'string'
        OR jsonb_typeof(guidance->'uncertainty') IS DISTINCT FROM 'string'
        OR jsonb_typeof(guidance->'next_checks') IS DISTINCT FROM 'array'
        OR EXISTS (SELECT 1 FROM jsonb_array_elements(guidance->'next_checks') e WHERE jsonb_typeof(e) <> 'string')
    ) THEN RAISE EXCEPTION 'Invalid AI guidance'; END IF;
    UPDATE ai_triage_queue SET status = CASE WHEN guidance IS NULL THEN 'failed' ELSE 'completed' END, updated_at = now()
      WHERE incident_id = target_id AND status = 'processing';
    IF NOT FOUND THEN RETURN false; END IF;
    IF guidance IS NOT NULL THEN UPDATE incidents SET ai_guidance = guidance WHERE id = target_id; END IF;
    RETURN true;
END;
$$;
