BEGIN;
DO $$
DECLARE
    iid bigint;
    claimed record;
    candidate text := 'ai-test-' || txid_current()::text;
BEGIN
    INSERT INTO alert_settings(name,value) VALUES ('ai_enabled','true')
    ON CONFLICT (name) DO UPDATE SET value = EXCLUDED.value;
    INSERT INTO incidents(fingerprint,environment,check_id,resource_name,category,severity,first_seen_at,last_seen_at)
    VALUES(candidate,'ai-sql-test','test.example.unique_order','test.example.unique_order','duplicate','error',now(),now()) RETURNING id INTO iid;
    -- Keep this isolated test from consuming an earlier real queue item.
    UPDATE ai_triage_queue SET status='cancelled' WHERE incident_id <> iid AND status='pending';
    SELECT * INTO STRICT claimed FROM claim_ai_triage();
    IF claimed.incident_id <> iid THEN RAISE EXCEPTION 'Unexpected claim'; END IF;
    IF EXISTS (SELECT 1 FROM claim_ai_triage()) THEN RAISE EXCEPTION 'Duplicate claim'; END IF;
    IF NOT finish_ai_triage(iid, '{"possible_cause":"Possible duplicate load", "next_checks":["Inspect ingestion"], "uncertainty":"Unconfirmed"}'::jsonb) THEN
        RAISE EXCEPTION 'Could not record guidance';
    END IF;
    IF finish_ai_triage(iid, NULL) THEN RAISE EXCEPTION 'Duplicate finish'; END IF;
    IF NOT EXISTS (SELECT 1 FROM incidents WHERE id=iid AND ai_guidance->>'uncertainty'='Unconfirmed' AND explanation IS NOT NULL) THEN
        RAISE EXCEPTION 'Guidance or fallback missing';
    END IF;
END;
$$;
ROLLBACK;
