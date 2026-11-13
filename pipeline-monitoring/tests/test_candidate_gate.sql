BEGIN;
INSERT INTO pipeline_runs(run_id, environment, candidate_id, started_at, completed_at, status)
VALUES ('candidate-gate-pass', 'candidate-validation', 'retail_candidate_abcdef123456', now(), now(), 'passed'),
       ('candidate-gate-wrong', 'candidate-validation', 'retail_candidate_123456abcdef', now(), now(), 'passed');
INSERT INTO run_check_results(run_id, check_id, result, dbt_status, observed_at)
VALUES ('candidate-gate-pass', 'test.project.quality', 'passed', 'pass', now()),
       ('candidate-gate-wrong', 'test.project.quality', 'passed', 'pass', now());
SELECT register_candidate_build('retail_candidate_abcdef123456', 'candidate-gate-pass', 'candidate-gate-policy', ARRAY['test.project.quality']);
DO $$
DECLARE decision jsonb;
BEGIN
  SELECT evaluate_publication_gate('candidate-gate-pass', 'candidate-gate-policy') INTO decision;
  IF decision->>'decision' <> 'eligible' THEN RAISE EXCEPTION 'Expected eligible candidate, got %', decision; END IF;
  SELECT evaluate_publication_gate('candidate-gate-wrong', 'candidate-gate-policy') INTO decision;
  IF decision->>'decision' <> 'blocked' OR decision->>'reason' <> 'Run is not bound to this candidate' THEN
    RAISE EXCEPTION 'Expected candidate binding block, got %', decision;
  END IF;
END $$;
ROLLBACK;
