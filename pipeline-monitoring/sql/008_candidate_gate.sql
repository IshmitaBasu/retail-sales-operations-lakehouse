-- Binds validation evidence to one immutable, isolated candidate namespace.
-- It does not move data, alter retail_marts, or refresh Power BI.
ALTER TABLE pipeline_runs ADD COLUMN IF NOT EXISTS candidate_id text;
ALTER TABLE pipeline_runs ADD CONSTRAINT pipeline_runs_candidate_id_format
    CHECK (candidate_id IS NULL OR candidate_id ~ '^retail_candidate_[0-9a-f]{12}$') NOT VALID;

CREATE TABLE IF NOT EXISTS candidate_builds (
    candidate_id text PRIMARY KEY CHECK (candidate_id ~ '^retail_candidate_[0-9a-f]{12}$'),
    source_schema text NOT NULL UNIQUE,
    model_schema text NOT NULL UNIQUE,
    created_at timestamptz NOT NULL DEFAULT now(),
    dbt_run_id text UNIQUE REFERENCES pipeline_runs(run_id),
    status text NOT NULL DEFAULT 'building' CHECK (status IN ('building', 'validated', 'blocked', 'abandoned')),
    source_snapshot_note text NOT NULL,
    approved_at timestamptz,
    approved_by text
);

ALTER TABLE gate_policies ADD COLUMN IF NOT EXISTS candidate_id text;
ALTER TABLE gate_policies ADD CONSTRAINT gate_policies_candidate_id_format
    CHECK (candidate_id IS NULL OR candidate_id ~ '^retail_candidate_[0-9a-f]{12}$') NOT VALID;

CREATE OR REPLACE FUNCTION register_candidate_build(
    target_candidate text, target_run text, target_policy text, target_checks text[])
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    check_name text;
BEGIN
    IF target_candidate !~ '^retail_candidate_[0-9a-f]{12}$' THEN
        RAISE EXCEPTION 'Invalid candidate identifier';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pipeline_runs WHERE run_id=target_run AND candidate_id=target_candidate) THEN
        RAISE EXCEPTION 'Run is not bound to this candidate';
    END IF;
    IF cardinality(target_checks) = 0 THEN RAISE EXCEPTION 'A candidate policy needs checks'; END IF;
    INSERT INTO candidate_builds(candidate_id, source_schema, model_schema, dbt_run_id, source_snapshot_note)
    VALUES (target_candidate, target_candidate || '_raw', target_candidate || '_marts', target_run,
      'Five deep clones are created sequentially; source writers must be quiesced for a consistent snapshot.')
    ON CONFLICT (candidate_id) DO NOTHING;
    INSERT INTO gate_policies(name, environment, max_age_seconds, candidate_id)
    VALUES (target_policy, 'candidate-validation', 3600, target_candidate)
    ON CONFLICT (name) DO NOTHING;
    FOREACH check_name IN ARRAY target_checks LOOP
      INSERT INTO gate_required_checks(policy_name, check_id) VALUES (target_policy, check_name)
      ON CONFLICT DO NOTHING;
    END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION evaluate_publication_gate(target_run text, target_policy text)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
    p gate_policies%ROWTYPE; r pipeline_runs%ROWTYPE; reason_text text; verdict text := 'blocked';
BEGIN
    SELECT * INTO p FROM gate_policies WHERE name=target_policy;
    IF NOT FOUND THEN RAISE EXCEPTION 'Unknown gate policy'; END IF;
    SELECT * INTO r FROM pipeline_runs WHERE run_id=target_run;
    IF NOT FOUND THEN RAISE EXCEPTION 'Unknown pipeline run'; END IF;
    IF r.environment <> p.environment THEN reason_text := 'Environment does not match policy';
    ELSIF p.candidate_id IS NOT NULL AND r.candidate_id IS DISTINCT FROM p.candidate_id THEN reason_text := 'Run is not bound to this candidate';
    ELSIF NOT EXISTS (SELECT 1 FROM gate_required_checks WHERE policy_name=p.name) THEN reason_text := 'No required checks configured';
    ELSIF r.status <> 'passed' OR r.completed_at IS NULL THEN reason_text := 'Run did not complete successfully';
    ELSIF r.completed_at > now() OR r.completed_at < now() - make_interval(secs => p.max_age_seconds) THEN reason_text := 'Run evidence is stale or has a future timestamp';
    ELSIF EXISTS (SELECT 1 FROM pipeline_runs newer WHERE newer.environment=r.environment
                  AND newer.candidate_id IS NOT DISTINCT FROM r.candidate_id AND newer.started_at > r.started_at) THEN reason_text := 'A newer run exists for this candidate';
    ELSIF EXISTS (SELECT 1 FROM gate_required_checks req LEFT JOIN run_check_results evidence ON evidence.run_id=r.run_id AND evidence.check_id=req.check_id
                  WHERE req.policy_name=p.name AND (evidence.result IS DISTINCT FROM 'passed' OR evidence.dbt_status NOT IN ('pass','success') OR evidence.dbt_status IS NULL))
      THEN reason_text := 'A required check is missing, failed or inconclusive';
    ELSE verdict := 'eligible'; reason_text := 'All configured checks passed for this candidate in the latest fresh run'; END IF;
    INSERT INTO gate_decisions(run_id,policy_name,decision,reason) VALUES (r.run_id,p.name,verdict,reason_text);
    IF p.candidate_id IS NOT NULL THEN UPDATE candidate_builds SET status=CASE WHEN verdict='eligible' THEN 'validated' ELSE 'blocked' END WHERE candidate_id=p.candidate_id; END IF;
    RETURN jsonb_build_object('run_id',r.run_id,'policy',p.name,'candidate_id',r.candidate_id,'decision',verdict,'reason',reason_text);
END;
$$;
