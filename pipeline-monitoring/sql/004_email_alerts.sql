-- Email alert dispatcher support. No messages are sent by this migration.
CREATE TABLE IF NOT EXISTS alert_settings (
    name text PRIMARY KEY,
    value text NOT NULL
);

ALTER TABLE alert_queue DROP CONSTRAINT IF EXISTS alert_queue_status_check;
ALTER TABLE alert_queue ADD CONSTRAINT alert_queue_status_check
    CHECK (status IN ('pending', 'sending', 'sent', 'failed', 'cancelled'));

CREATE OR REPLACE FUNCTION claim_email_alert()
RETURNS TABLE(queue_id bigint, incident_id bigint, check_id text, category text,
              explanation text, recipient text)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE alert_queue q SET status = 'cancelled', updated_at = now()
     FROM incidents i WHERE q.incident_id = i.id AND q.channel = 'email'
       AND q.status = 'pending' AND i.status = 'resolved';
    RETURN QUERY
    WITH candidate AS (
        SELECT q.id FROM alert_queue q JOIN incidents i ON i.id = q.incident_id
        WHERE q.channel = 'email' AND q.status = 'pending' AND i.status <> 'resolved'
          AND EXISTS (SELECT 1 FROM alert_settings s WHERE s.name = 'email_recipient' AND s.value <> '')
        ORDER BY q.id FOR UPDATE OF q SKIP LOCKED LIMIT 1
    ), claimed AS (
        UPDATE alert_queue q SET status = 'sending', updated_at = now()
        FROM candidate c WHERE q.id = c.id RETURNING q.id, q.incident_id
    )
    SELECT c.id, i.id, i.check_id, i.category, i.explanation,
           (SELECT s.value FROM alert_settings s WHERE s.name = 'email_recipient')
    FROM claimed c JOIN incidents i ON i.id = c.incident_id;
END;
$$;

CREATE OR REPLACE FUNCTION finish_email_alert(alert_id bigint, delivered boolean)
RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE incident bigint; destination text;
BEGIN
    UPDATE alert_queue SET status = CASE WHEN delivered THEN 'sent' ELSE 'failed' END, updated_at = now()
     WHERE id = alert_id AND channel = 'email' AND status = 'sending' RETURNING incident_id INTO incident;
    IF incident IS NULL THEN RETURN false; END IF;
    SELECT value INTO destination FROM alert_settings WHERE name = 'email_recipient';
    INSERT INTO notifications (incident_id, channel, destination, outcome)
    VALUES (incident, 'email', COALESCE(destination, 'unknown'), CASE WHEN delivered THEN 'sent' ELSE 'failed' END);
    RETURN true;
END;
$$;
