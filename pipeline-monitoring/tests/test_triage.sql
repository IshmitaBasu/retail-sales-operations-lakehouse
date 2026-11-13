-- Run in a transaction and roll back all fixtures.
BEGIN;
DO $$
DECLARE
    first_run jsonb := '{"schema_version":1,"run_id":"triage-sql-run-1","environment":"triage-sql-test","started_at":"2026-01-01T00:00:00Z","completed_at":"2026-01-01T00:00:00Z","dbt_exit_code":1,"artifact_available":true,"events":[{"event_id":"triage-sql-event-1","check_id":"test.example.unique_order_id","result":"failed","observed_at":"2026-01-01T00:00:00Z","dbt_status":"fail"}]}'::jsonb;
    second_run jsonb;
    iid bigint;
BEGIN
    PERFORM ingest_dbt_run(first_run);
    SELECT id INTO STRICT iid FROM incidents WHERE environment = 'triage-sql-test';
    IF NOT EXISTS (SELECT 1 FROM incidents WHERE id = iid AND category = 'duplicate'
                   AND owner = 'data-team' AND explanation LIKE 'Possible cause:%') THEN
        RAISE EXCEPTION 'Expected triage not generated';
    END IF;
    second_run := jsonb_set(jsonb_set(first_run, '{run_id}', '"triage-sql-run-2"'),
                            '{events,0,event_id}', '"triage-sql-event-2"');
    PERFORM ingest_dbt_run(second_run);
    IF (SELECT count(*) FROM alert_queue WHERE incident_id = iid) <> 2
       OR (SELECT count(DISTINCT channel) FROM alert_queue WHERE incident_id = iid) <> 2 THEN
        RAISE EXCEPTION 'Expected one queue entry per channel';
    END IF;
    IF (SELECT occurrence_count FROM incidents WHERE id = iid) <> 2 THEN
        RAISE EXCEPTION 'Repeated failure did not update incident';
    END IF;
END;
$$;
ROLLBACK;
