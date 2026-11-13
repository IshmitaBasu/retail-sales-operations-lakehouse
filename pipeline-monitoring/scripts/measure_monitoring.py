"""Print portfolio metrics from the local monitoring database without changing data."""
from __future__ import annotations
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
QUERY = """
SELECT 'incidents_detected', count(*) FROM incidents
UNION ALL SELECT 'additional_failures_grouped', COALESCE(sum(GREATEST(occurrence_count - 1, 0)), 0) FROM incidents
UNION ALL SELECT 'classified_incidents', count(*) FILTER (WHERE category IS NOT NULL) FROM incidents
UNION ALL SELECT 'median_event_intake_seconds', COALESCE(percentile_cont(0.5) WITHIN GROUP (ORDER BY EXTRACT(EPOCH FROM (received_at-observed_at))) FILTER (WHERE received_at>=observed_at), 0) FROM incident_events
UNION ALL SELECT 'candidate_gate_decisions', count(*) FROM gate_decisions;
"""
def main() -> int:
    return subprocess.run(['docker', 'compose', 'exec', '-T', 'postgres', 'psql', '-U', 'monitoring', '-d', 'monitoring', '-P', 'tuples_only=on', '-c', QUERY], cwd=ROOT / 'pipeline-monitoring', check=False).returncode
if __name__ == '__main__': raise SystemExit(main())
