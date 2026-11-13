-- Gate decisions are evidence evaluations, not data promotion or Power BI refresh.
CREATE TABLE IF NOT EXISTS run_check_results (
    run_id text NOT NULL REFERENCES pipeline_runs(run_id),
    check_id text NOT NULL,
    result text NOT NULL CHECK (result IN ('passed', 'failed')),
    dbt_status text,
    observed_at timestamptz NOT NULL,
    PRIMARY KEY (run_id, check_id)
);

CREATE TABLE IF NOT EXISTS gate_policies (
    name text PRIMARY KEY,
    environment text NOT NULL,
    max_age_seconds integer NOT NULL CHECK (max_age_seconds BETWEEN 1 AND 86400)
);

CREATE TABLE IF NOT EXISTS gate_required_checks (
    policy_name text NOT NULL REFERENCES gate_policies(name),
    check_id text NOT NULL,
    PRIMARY KEY (policy_name, check_id)
);

CREATE TABLE IF NOT EXISTS gate_decisions (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    run_id text NOT NULL REFERENCES pipeline_runs(run_id),
    policy_name text NOT NULL REFERENCES gate_policies(name),
    evaluated_at timestamptz NOT NULL DEFAULT now(),
    decision text NOT NULL CHECK (decision IN ('eligible', 'blocked')),
    reason text NOT NULL
);

CREATE OR REPLACE FUNCTION evaluate_publication_gate(target_run text, target_policy text)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
    p gate_policies%ROWTYPE;
    r pipeline_runs%ROWTYPE;
    reason_text text;
    verdict text := 'blocked';
BEGIN
    SELECT * INTO p FROM gate_policies WHERE name=target_policy;
    IF NOT FOUND THEN RAISE EXCEPTION 'Unknown gate policy'; END IF;
    SELECT * INTO r FROM pipeline_runs WHERE run_id=target_run;
    IF NOT FOUND THEN RAISE EXCEPTION 'Unknown pipeline run'; END IF;
    IF r.environment <> p.environment THEN
        reason_text := 'Environment does not match policy';
    ELSIF NOT EXISTS (SELECT 1 FROM gate_required_checks WHERE policy_name=p.name) THEN
        reason_text := 'No required checks configured';
    ELSIF r.status <> 'passed' OR r.completed_at IS NULL THEN
        reason_text := 'Run did not complete successfully';
    ELSIF r.completed_at > now() OR r.completed_at < now() - make_interval(secs => p.max_age_seconds) THEN
        reason_text := 'Run evidence is stale or has a future timestamp';
    ELSIF EXISTS (SELECT 1 FROM pipeline_runs newer WHERE newer.environment=r.environment AND newer.started_at > r.started_at) THEN
        reason_text := 'A newer run exists for this environment';
    ELSIF EXISTS (
        SELECT 1 FROM gate_required_checks req LEFT JOIN run_check_results evidence
            ON evidence.run_id=r.run_id AND evidence.check_id=req.check_id
        WHERE req.policy_name=p.name AND (evidence.result IS DISTINCT FROM 'passed'
             OR evidence.dbt_status NOT IN ('pass', 'success') OR evidence.dbt_status IS NULL)
    ) THEN
        reason_text := 'A required check is missing, failed or inconclusive';
    ELSE
        verdict := 'eligible';
        reason_text := 'All configured checks passed in the latest fresh run';
    END IF;
    INSERT INTO gate_decisions(run_id,policy_name,decision,reason) VALUES (r.run_id,p.name,verdict,reason_text);
    RETURN jsonb_build_object('run_id',r.run_id,'policy',p.name,'decision',verdict,'reason',reason_text);
END;
$$;

-- This demonstration policy applies only to isolated SQL fixtures. It does not
-- constitute a production retail-mart policy or authorize publication.
INSERT INTO gate_policies(name,environment,max_age_seconds) VALUES ('scenario-demo','workflow-test-scenarios',3600)
ON CONFLICT (name) DO NOTHING;
INSERT INTO gate_required_checks(policy_name,check_id) VALUES
 ('scenario-demo','test.retail_monitoring_scenarios.assert_orders_unique'),
 ('scenario-demo','test.retail_monitoring_scenarios.assert_orders_customer_not_null'),
 ('scenario-demo','test.retail_monitoring_scenarios.assert_orders_stale'),
 ('scenario-demo','test.retail_monitoring_scenarios.assert_orders_schema_contract')
ON CONFLICT DO NOTHING;
