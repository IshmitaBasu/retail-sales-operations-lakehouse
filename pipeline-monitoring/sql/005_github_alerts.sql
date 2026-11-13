-- A claimed issue is never automatically retried: a network failure can occur
-- after GitHub creates an issue, leaving delivery uncertain.
CREATE OR REPLACE FUNCTION claim_github_alert()
RETURNS TABLE(queue_id bigint, incident_id bigint, check_id text, category text,
              explanation text, repo_owner text, repo_name text)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE alert_queue q SET status = 'cancelled', updated_at = now()
    FROM incidents i WHERE q.incident_id = i.id AND q.channel = 'github_issue'
      AND q.status = 'pending' AND i.status = 'resolved';
    RETURN QUERY
    WITH candidate AS (
        SELECT q.id FROM alert_queue q JOIN incidents i ON i.id = q.incident_id
        WHERE q.channel = 'github_issue' AND q.status = 'pending' AND i.status <> 'resolved'
          AND EXISTS (SELECT 1 FROM alert_settings s WHERE s.name = 'github_repository'
                      AND s.value ~ '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')
        ORDER BY q.id FOR UPDATE OF q SKIP LOCKED LIMIT 1
    ), claimed AS (
        UPDATE alert_queue q SET status = 'sending', updated_at = now()
        FROM candidate c WHERE q.id = c.id RETURNING q.id, q.incident_id
    )
    SELECT c.id, i.id, i.check_id, i.category, i.explanation,
           split_part(s.value, '/', 1), split_part(s.value, '/', 2)
      FROM claimed c JOIN incidents i ON i.id = c.incident_id
      JOIN alert_settings s ON s.name = 'github_repository';
END;
$$;

CREATE OR REPLACE FUNCTION finish_github_alert(alert_id bigint, delivered boolean, issue_url text DEFAULT NULL)
RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE incident bigint; destination text;
BEGIN
    SELECT value INTO destination FROM alert_settings WHERE name = 'github_repository';
    IF delivered AND (issue_url IS NULL OR destination IS NULL OR
       NOT starts_with(issue_url, 'https://github.com/' || destination || '/issues/')) THEN
        RAISE EXCEPTION 'Invalid issue URL';
    END IF;
    UPDATE alert_queue SET status = CASE WHEN delivered THEN 'sent' ELSE 'failed' END, updated_at = now()
      WHERE id = alert_id AND channel = 'github_issue' AND status = 'sending' RETURNING incident_id INTO incident;
    IF incident IS NULL THEN RETURN false; END IF;
    IF delivered THEN UPDATE incidents SET github_issue_url = issue_url WHERE id = incident; END IF;
    INSERT INTO notifications (incident_id, channel, destination, outcome)
    VALUES (incident, 'github_issue', COALESCE(destination, 'unknown'), CASE WHEN delivered THEN 'sent' ELSE 'failed' END);
    RETURN true;
END;
$$;
