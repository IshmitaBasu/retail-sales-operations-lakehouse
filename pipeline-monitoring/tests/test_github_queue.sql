BEGIN;
DO $$
DECLARE
    payload jsonb := '{"schema_version":1,"run_id":"github-test-run","environment":"github-sql-test","started_at":"2026-01-01T00:00:00Z","completed_at":"2026-01-01T00:00:00Z","dbt_exit_code":1,"artifact_available":true,"events":[{"event_id":"github-test-event","check_id":"test.example.unique_order_id","result":"failed","observed_at":"2026-01-01T00:00:00Z","dbt_status":"fail"}]}'::jsonb;
    claimed record;
BEGIN
    INSERT INTO alert_settings (name, value) VALUES ('github_repository', 'demo/repo')
    ON CONFLICT (name) DO UPDATE SET value = EXCLUDED.value;
    PERFORM ingest_dbt_run(payload);
    SELECT * INTO STRICT claimed FROM claim_github_alert();
    IF claimed.repo_owner <> 'demo' OR claimed.repo_name <> 'repo' THEN RAISE EXCEPTION 'Wrong repository'; END IF;
    IF EXISTS (SELECT 1 FROM claim_github_alert()) THEN RAISE EXCEPTION 'Issue claimed twice'; END IF;
    IF NOT finish_github_alert(claimed.queue_id, true, 'https://github.com/demo/repo/issues/1') THEN RAISE EXCEPTION 'Could not finish'; END IF;
    IF finish_github_alert(claimed.queue_id, true, 'https://github.com/demo/repo/issues/1') THEN RAISE EXCEPTION 'Finished twice'; END IF;
    IF NOT EXISTS (SELECT 1 FROM incidents WHERE id = claimed.incident_id AND github_issue_url = 'https://github.com/demo/repo/issues/1') THEN
        RAISE EXCEPTION 'Missing issue URL';
    END IF;
END;
$$;
ROLLBACK;
