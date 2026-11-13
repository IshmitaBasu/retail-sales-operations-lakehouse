-- Apply once after 001_schema.sql; safe to reapply after changes.
CREATE OR REPLACE FUNCTION ingest_dbt_run(payload jsonb) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
    env text := payload->>'environment';
    rid text := payload->>'run_id';
    candidate text := payload->>'candidate_id';
    finished timestamptz;
    item jsonb;
    event_list jsonb;
    check_key text;
    fingerprint_key text;
    incident_id bigint;
    observed timestamptz;
    category_name text;
    created_count integer := 0;
    repeated_count integer := 0;
    resolved_count integer := 0;
    recorded_count integer := 0;
BEGIN
    IF jsonb_typeof(payload) IS DISTINCT FROM 'object'
       OR payload->>'schema_version' IS DISTINCT FROM '1'
       OR COALESCE(env, '') = '' OR COALESCE(rid, '') = ''
       OR jsonb_typeof(payload->'events') IS DISTINCT FROM 'array'
       OR jsonb_typeof(payload->'artifact_available') IS DISTINCT FROM 'boolean'
       OR jsonb_typeof(payload->'dbt_exit_code') IS DISTINCT FROM 'number'
       OR payload->>'started_at' IS NULL OR payload->>'completed_at' IS NULL THEN
        RAISE EXCEPTION 'Invalid dbt run envelope';
    END IF;
    IF candidate IS NOT NULL AND candidate !~ '^retail_candidate_[0-9a-f]{12}$' THEN
        RAISE EXCEPTION 'Invalid candidate identifier';
    END IF;
    finished := (payload->>'completed_at')::timestamptz;
    IF finished < (payload->>'started_at')::timestamptz THEN
        RAISE EXCEPTION 'Run completed before it started';
    END IF;

    -- Serialize processing by environment, including duplicate deliveries and
    -- racing pass/fail events for the same check.
    PERFORM pg_advisory_xact_lock(hashtextextended(env, 0));
    INSERT INTO pipeline_runs (run_id, environment, candidate_id, started_at, completed_at, status)
    VALUES (rid, env, candidate, (payload->>'started_at')::timestamptz, finished,
        CASE WHEN NOT (payload->>'artifact_available')::boolean THEN 'incomplete'
             WHEN (payload->>'dbt_exit_code')::integer <> 0 THEN 'failed'
             ELSE 'passed' END)
    ON CONFLICT (run_id) DO NOTHING;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('run_id', rid, 'duplicate_run', true);
    END IF;

    event_list := payload->'events';
    IF NOT (payload->>'artifact_available')::boolean THEN
        event_list := event_list || jsonb_build_array(jsonb_build_object(
            'event_id', rid || ':pipeline.execution', 'check_id', 'pipeline.execution',
            'result', 'failed', 'observed_at', payload->>'completed_at', 'dbt_status', 'missing_artifact'));
    ELSIF (payload->>'dbt_exit_code')::integer = 0 THEN
        event_list := event_list || jsonb_build_array(jsonb_build_object(
            'event_id', rid || ':pipeline.execution', 'check_id', 'pipeline.execution',
            'result', 'passed', 'observed_at', payload->>'completed_at', 'dbt_status', 'success'));
    END IF;

    FOR item IN SELECT value FROM jsonb_array_elements(event_list) LOOP
        check_key := item->>'check_id';
        IF COALESCE(check_key, '') = '' OR COALESCE(item->>'event_id', '') = ''
           OR COALESCE(item->>'result', '') NOT IN ('passed', 'failed')
           OR item->>'observed_at' IS NULL THEN
            RAISE EXCEPTION 'Invalid check event';
        END IF;
        observed := (item->>'observed_at')::timestamptz;
        -- Keep all executed results, including passes without an open incident,
        -- so a publication policy can require affirmative evidence.
        INSERT INTO run_check_results (run_id, check_id, result, dbt_status, observed_at)
        VALUES (rid, check_key, item->>'result', item->>'dbt_status', observed);
        fingerprint_key := md5(jsonb_build_array(env, check_key)::text);
        IF EXISTS (SELECT 1 FROM incident_events WHERE event_id = item->>'event_id') THEN
            CONTINUE;
        END IF;
        SELECT id INTO incident_id FROM incidents
         WHERE fingerprint = fingerprint_key AND status IN ('open', 'investigating')
         FOR UPDATE;
        IF item->>'result' = 'failed' THEN
            IF incident_id IS NULL THEN
                category_name := CASE
                    WHEN check_key = 'pipeline.execution' THEN 'pipeline_execution'
                    WHEN check_key ILIKE '%unique%' THEN 'duplicate'
                    WHEN check_key ILIKE '%not_null%' THEN 'missing_value'
                    WHEN check_key ILIKE '%relationship%' THEN 'relationship'
                    WHEN check_key ILIKE '%stale%' OR check_key ILIKE '%freshness%' THEN 'freshness'
                    WHEN check_key ILIKE '%schema%' AND item->>'dbt_status' = 'error' THEN 'schema_change'
                    WHEN item->>'dbt_status' = 'error' THEN 'execution_error'
                    ELSE 'data_quality' END;
                INSERT INTO incidents (fingerprint, environment, check_id, resource_name,
                    category, severity, first_seen_at, last_seen_at)
                VALUES (fingerprint_key, env, check_key, check_key, category_name, 'error', observed, observed)
                RETURNING id INTO incident_id;
                created_count := created_count + 1;
            ELSE
                UPDATE incidents SET occurrence_count = occurrence_count + 1,
                    first_seen_at = LEAST(first_seen_at, observed), last_seen_at = GREATEST(last_seen_at, observed)
                    WHERE id = incident_id;
                repeated_count := repeated_count + 1;
            END IF;
        ELSIF incident_id IS NOT NULL THEN
            -- A late pass cannot close a more recently observed failure.
            UPDATE incidents SET status = 'resolved', resolved_at = observed
                WHERE id = incident_id AND observed >= last_seen_at;
            IF FOUND THEN resolved_count := resolved_count + 1; END IF;
        END IF;
        IF incident_id IS NOT NULL THEN
            INSERT INTO incident_events (incident_id, event_id, run_id, observed_at, result, details)
            VALUES (incident_id, item->>'event_id', rid, observed, item->>'result',
                jsonb_build_object('dbt_status', item->>'dbt_status', 'failure_count', item->'failure_count'));
            recorded_count := recorded_count + 1;
        END IF;
        incident_id := NULL;
    END LOOP;
    RETURN jsonb_build_object('run_id', rid, 'duplicate_run', false, 'created', created_count,
        'repeated', repeated_count, 'resolved', resolved_count, 'events_recorded', recorded_count);
END;
$$;
