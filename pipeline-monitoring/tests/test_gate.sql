BEGIN;
DO $$
DECLARE
    suffix text := txid_current()::text;
    policy text := 'gate-test-' || suffix;
    env text := 'workflow-test-gate-' || suffix;
    run_a text := 'gate-run-a-' || suffix;
    run_b text := 'gate-run-b-' || suffix;
    answer jsonb;
BEGIN
    INSERT INTO gate_policies VALUES (policy, env, 3600);
    INSERT INTO pipeline_runs(run_id,environment,started_at,completed_at,status)
    VALUES(run_a,env,now()-interval '1 minute',now()-interval '30 seconds','passed');
    answer := evaluate_publication_gate(run_a,policy);
    IF answer->>'decision' <> 'blocked' THEN RAISE EXCEPTION 'Empty policy was accepted'; END IF;
    INSERT INTO gate_required_checks VALUES (policy,'test.required.first'),(policy,'test.required.second');
    INSERT INTO run_check_results VALUES(run_a,'test.required.first','passed','pass',now());
    answer := evaluate_publication_gate(run_a,policy);
    IF answer->>'decision' <> 'blocked' THEN RAISE EXCEPTION 'Missing evidence was accepted'; END IF;
    INSERT INTO run_check_results VALUES(run_a,'test.required.second','failed','fail',now());
    answer := evaluate_publication_gate(run_a,policy);
    IF answer->>'decision' <> 'blocked' THEN RAISE EXCEPTION 'Failed check was accepted'; END IF;
    UPDATE run_check_results SET result='passed',dbt_status='pass' WHERE run_id=run_a AND check_id='test.required.second';
    answer := evaluate_publication_gate(run_a,policy);
    IF answer->>'decision' <> 'eligible' THEN RAISE EXCEPTION 'Complete passing run was blocked'; END IF;
    UPDATE pipeline_runs SET completed_at=now()-interval '2 hours' WHERE run_id=run_a;
    answer := evaluate_publication_gate(run_a,policy);
    IF answer->>'decision' <> 'blocked' THEN RAISE EXCEPTION 'Stale evidence was accepted'; END IF;
    UPDATE pipeline_runs SET completed_at=now()-interval '30 seconds' WHERE run_id=run_a;
    INSERT INTO pipeline_runs(run_id,environment,started_at,completed_at,status)
    VALUES(run_b,env,now()-interval '10 seconds',now(),'failed');
    answer := evaluate_publication_gate(run_a,policy);
    IF answer->>'decision' <> 'blocked' THEN RAISE EXCEPTION 'Superseded run was accepted'; END IF;
    answer := evaluate_publication_gate(run_b,policy);
    IF answer->>'decision' <> 'blocked' THEN RAISE EXCEPTION 'Failed run was accepted'; END IF;
END;
$$;
ROLLBACK;
