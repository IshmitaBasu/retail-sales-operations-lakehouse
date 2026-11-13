"""Build and validate a new isolated candidate; never publishes it."""
from __future__ import annotations

import argparse, copy, json, os, re, subprocess, sys, tempfile
from pathlib import Path
import yaml

ROOT = Path(__file__).resolve().parents[2]
DBT = ROOT / '.venv' / 'Scripts' / 'dbt.exe'
PROFILE = ROOT / '.dbt' / 'profiles.yml'
COLLECTOR = ROOT / 'pipeline-monitoring' / 'scripts' / 'collect_dbt_results.py'

def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('candidate_id')
    parser.add_argument('--webhook', default=os.getenv('MONITORING_WEBHOOK_URL'))
    args = parser.parse_args()
    if not re.fullmatch(r'retail_candidate_[0-9a-f]{12}', args.candidate_id):
        parser.error('candidate_id must be retail_candidate_<12 lowercase hex>')
    if not args.webhook: parser.error('MONITORING_WEBHOOK_URL is required')
    profile = yaml.safe_load(PROFILE.read_text(encoding='utf-8'))
    base = profile['retail_sales_operations_lakehouse']['outputs'][profile['retail_sales_operations_lakehouse']['target']]
    if base.get('catalog') != 'workspace' or base.get('schema') != 'retail':
        parser.error('local dbt profile is not the expected workspace.retail target')
    temporary = copy.deepcopy(profile); candidate = copy.deepcopy(base); candidate['schema'] = args.candidate_id
    temporary['retail_sales_operations_lakehouse']['outputs'] = {'candidate': candidate}; temporary['retail_sales_operations_lakehouse']['target'] = 'candidate'
    with tempfile.TemporaryDirectory(prefix='retail-candidate-profile-') as directory:
        Path(directory, 'profiles.yml').write_text(yaml.safe_dump(temporary), encoding='utf-8')
        command = [sys.executable, str(COLLECTOR), '--dbt', str(DBT), '--project-dir', str(ROOT),
                   '--environment', 'candidate-validation', '--candidate-id', args.candidate_id, '--webhook', args.webhook,
                   '--', 'build', '--profiles-dir', directory, '--vars', json.dumps({'retail_source_schema': args.candidate_id + '_raw'}),
                   '--exclude', 'resource_type:seed']
        result = subprocess.run(command, cwd=ROOT, check=False)
    return result.returncode

if __name__ == '__main__': raise SystemExit(main())
