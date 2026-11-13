"""Run isolated synthetic dbt checks and deliver results to local monitoring.

Requires the existing dbt Databricks profile and local n8n/Postgres services.
No lakehouse tables are read or modified; dbt executes literal SQL fixtures.
"""
from __future__ import annotations
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import argparse

ROOT = Path(__file__).resolve().parents[2]
MONITOR = ROOT / 'pipeline-monitoring'
PROJECT = MONITOR / 'scenarios' / 'dbt_project'
DBT = ROOT / '.venv' / 'Scripts' / 'dbt.exe'
COLLECTOR = MONITOR / 'scripts' / 'collect_dbt_results.py'
RUNS = ['duplicate_orders', 'duplicate_orders', 'null_customer', 'stale_orders', 'schema_change', 'healthy']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--quick', action='store_true', help='Run one duplicate failure and one healthy recovery')
    args = parser.parse_args()
    scenarios = ['duplicate_orders', 'healthy'] if args.quick else RUNS
    if not DBT.exists():
        print('Project dbt executable not found.', file=sys.stderr)
        return 1
    local_env = dict(os.environ)
    for line in (MONITOR / '.env').read_text(encoding='utf-8').splitlines():
        if line.startswith('MONITORING_WEBHOOK_TOKEN='):
            local_env['MONITORING_WEBHOOK_TOKEN'] = line.split('=', 1)[1]
    if not local_env.get('MONITORING_WEBHOOK_TOKEN'):
        print('Monitoring webhook token is not configured.', file=sys.stderr)
        return 1
    for number, scenario in enumerate(scenarios, 1):
        print(f'[{number}/{len(scenarios)}] {scenario}', flush=True)
        command = [sys.executable, str(COLLECTOR), '--dbt', str(DBT), '--project-dir', str(PROJECT),
                   '--environment', 'workflow-test-scenarios', '--webhook', 'http://localhost:5678/webhook/retail-dbt',
                   '--', 'test', '--profiles-dir', str(ROOT / '.dbt'), '--vars', json.dumps({'scenario': scenario})]
        result = subprocess.run(command, cwd=ROOT, env=local_env, capture_output=True, text=True)
        delivered = re.search(r'Monitoring event delivered for run ([0-9a-f-]+) \((\d+) results\)', result.stdout)
        if not delivered or int(delivered.group(2)) != 4:
            print('Expected four check results delivered; inspect the local dbt logs and n8n executions.', file=sys.stderr)
            return 1
        expected_pass = scenario == 'healthy'
        if (result.returncode == 0) != expected_pass:
            print(f'Unexpected dbt outcome for {scenario}; run {delivered.group(1)}.', file=sys.stderr)
            return 1
        run_id = delivered.group(1)
        query = f"SELECT evaluate_publication_gate('{run_id}', 'scenario-demo')->>'decision';"
        decision = subprocess.run(['docker', 'compose', 'exec', '-T', 'postgres', 'psql', '-U', 'monitoring',
                                   '-d', 'monitoring', '-tA', '-v', 'ON_ERROR_STOP=1', '-c', query],
                                  cwd=MONITOR, capture_output=True, text=True)
        expected_decision = 'eligible' if expected_pass else 'blocked'
        if decision.returncode or decision.stdout.strip() != expected_decision:
            print(f'Gate did not return {expected_decision} for run {run_id}.', file=sys.stderr)
            return 1
        print(f'  Recorded run {run_id}; gate decision: {expected_decision}.', flush=True)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
