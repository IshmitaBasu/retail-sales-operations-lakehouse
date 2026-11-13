"""Test the decision gate via the live local webhook; no alerts are sent."""
import json
from datetime import datetime, timezone
from pathlib import Path
import subprocess
import uuid
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[1]
CHECKS = [
    'test.retail_monitoring_scenarios.assert_orders_unique',
    'test.retail_monitoring_scenarios.assert_orders_customer_not_null',
    'test.retail_monitoring_scenarios.assert_orders_stale',
    'test.retail_monitoring_scenarios.assert_orders_schema_contract',
]


def run(result):
    run_id = str(uuid.uuid4())
    now = datetime.now(timezone.utc).isoformat()
    events = []
    for index, check in enumerate(CHECKS):
        failed = result == 'failed' and index == 0
        events.append({'event_id': str(uuid.uuid4()), 'check_id': check,
                       'result': 'failed' if failed else 'passed',
                       'dbt_status': 'fail' if failed else 'pass', 'observed_at': now})
    payload = {'schema_version': 1, 'run_id': run_id, 'environment': 'workflow-test-scenarios',
               'started_at': now, 'completed_at': now, 'artifact_available': True,
               'dbt_exit_code': 1 if result == 'failed' else 0, 'events': events}
    token = next(line.split('=', 1)[1] for line in (ROOT / '.env').read_text().splitlines()
                 if line.startswith('MONITORING_WEBHOOK_TOKEN='))
    request = Request('http://localhost:5678/webhook/retail-dbt', json.dumps(payload).encode(),
                      {'Content-Type': 'application/json', 'Authorization': 'Bearer ' + token}, method='POST')
    with urlopen(request, timeout=20) as response:
        assert response.status == 200
    query = f"SELECT evaluate_publication_gate('{run_id}', 'scenario-demo')->>'decision';"
    process = subprocess.run(['docker', 'compose', 'exec', '-T', 'postgres', 'psql', '-U', 'monitoring',
                              '-d', 'monitoring', '-tA', '-v', 'ON_ERROR_STOP=1', '-c', query],
                             cwd=ROOT, capture_output=True, text=True, check=True)
    return process.stdout.strip()


if __name__ == '__main__':
    assert run('failed') == 'blocked'
    assert run('passed') == 'eligible'
    print('Live webhook gate test passed: failing run blocked and passing run eligible.')
