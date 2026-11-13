"""Register a candidate's required checks and record a gate decision."""
from __future__ import annotations
import argparse, re, subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
def quote(value: str) -> str: return "'" + value.replace("'", "''") + "'"
def main() -> int:
    p = argparse.ArgumentParser(description=__doc__); p.add_argument('candidate_id'); p.add_argument('run_id'); args = p.parse_args()
    if not re.fullmatch(r'retail_candidate_[0-9a-f]{12}', args.candidate_id): p.error('invalid candidate id')
    policy = 'candidate-' + args.candidate_id.rsplit('_', 1)[1]
    query = ("SELECT register_candidate_build(" + quote(args.candidate_id) + "," + quote(args.run_id) + "," + quote(policy) +
             ", ARRAY(SELECT check_id FROM run_check_results WHERE run_id=" + quote(args.run_id) + ")); " +
             "SELECT evaluate_publication_gate(" + quote(args.run_id) + "," + quote(policy) + ");")
    command = ['docker', 'compose', 'exec', '-T', 'postgres', 'psql', '-v', 'ON_ERROR_STOP=1', '-U', 'monitoring', '-d', 'monitoring', '-tA', '-c', query]
    return subprocess.run(command, cwd=ROOT / 'pipeline-monitoring', check=False).returncode
if __name__ == '__main__': raise SystemExit(main())
