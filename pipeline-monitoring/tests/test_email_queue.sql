BEGIN;
DO $$
DECLARE
    payload jsonb := '{"schema_version":1,"run_id":"email-test-run","environment":"email-sql-test","started_at":"2026-01-01T00:00:00Z","completed_at":"2026-01-01T00:00:00Z","dbt_exit_code":1,"artifact_available":true,"events":[{"event_id":"email-test-event","check_id":"test.example.unique_order_id","result":"failed","observed_at":"2026-01-01T00:00:00Z","dbt_status":"fail"}]}'::jsonb;
    claimed record;
BEGIN
    INSERT INTO alert_settings (name, value) VALUES ('email_recipient', 'test@example.invalid')
    ON CONFLICT (name) DO UPDATE SET value = EXCLUDED.value;
    PERFORM ingest_dbt_run(payload);
    SELECT * INTO STRICT claimed FROM claim_email_alert();
    IF claimed.recipient <> 'test@example.invalid' THEN RAISE EXCEPTION 'Wrong recipient'; END IF;
    IF EXISTS (SELECT 1 FROM claim_email_alert()) THEN RAISE EXCEPTION 'Email claimed twice'; END IF;
    IF NOT finish_email_alert(claimed.queue_id, true) THEN RAISE EXCEPTION 'Could not finish'; END IF;
    IF finish_email_alert(claimed.queue_id, true) THEN RAISE EXCEPTION 'Finished twice'; END IF;
    IF NOT EXISTS (SELECT 1 FROM notifications WHERE incident_id = claimed.incident_id AND outcome = 'sent') THEN
        RAISE EXCEPTION 'Missing notification record';
    END IF;
END;
$$;
ROLLBACK;
