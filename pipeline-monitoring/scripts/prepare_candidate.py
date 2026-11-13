"""Create a new isolated raw-data candidate using the existing dbt profile.

This prepares sources only; it does not build marts, publish data or refresh
Power BI. Candidates are never overwritten or automatically deleted.
"""
from __future__ import annotations

import copy
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import uuid
import yaml

ROOT = Path(__file__).resolve().parents[2]
PROFILE = ROOT / '.dbt' / 'profiles.yml'
DBT = ROOT / '.venv' / 'Scripts' / 'dbt.exe'


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verify', help='Read counts from an existing candidate schema prefix')
    args = parser.parse_args()
    if not PROFILE.exists() or not DBT.exists():
        print('Existing local dbt profile or dbt executable not found.', file=sys.stderr)
        return 1
    data = yaml.safe_load(PROFILE.read_text(encoding='utf-8'))
    profile = data['retail_sales_operations_lakehouse']
    original = profile['outputs'][profile['target']]
    if original.get('type') != 'databricks' or original.get('catalog') != 'workspace' or original.get('schema') != 'retail':
        print('The existing dbt target does not match the expected workspace.retail configuration.', file=sys.stderr)
        return 1
    candidate = args.verify or ('retail_candidate_' + uuid.uuid4().hex[:12])
    if not re.fullmatch(r'retail_candidate_[0-9a-f]{12}', candidate):
        print('Invalid candidate prefix.', file=sys.stderr)
        return 1
    temporary_profile = copy.deepcopy(data)
    output = copy.deepcopy(original)
    output['schema'] = candidate
    temporary_profile['retail_sales_operations_lakehouse']['outputs'] = {'candidate': output}
    temporary_profile['retail_sales_operations_lakehouse']['target'] = 'candidate'
    with tempfile.TemporaryDirectory(prefix='retail-candidate-profile-') as directory:
        Path(directory, 'profiles.yml').write_text(yaml.safe_dump(temporary_profile), encoding='utf-8')
        operation = 'verify_monitoring_candidate' if args.verify else 'prepare_monitoring_candidate'
        command = [str(DBT), 'run-operation', operation, '--profiles-dir', directory,
                   '--project-dir', str(ROOT), '--target-path', str(Path(directory, 'target'))]
        result = subprocess.run(command, cwd=ROOT, env=os.environ.copy(), check=False)
    if result.returncode:
        print(f'Candidate operation failed; objects may remain under {candidate}_raw.', file=sys.stderr)
        return 1
    print(f'Candidate source schema: workspace.{candidate}_raw')
    print('No marts were built or promoted, and Power BI was not refreshed.')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
