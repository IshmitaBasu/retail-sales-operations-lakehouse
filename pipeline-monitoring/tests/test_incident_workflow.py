"""Exercise an activated local workflow with isolated, clearly labeled events.

Run explicitly: python tests/test_incident_workflow.py
This writes test incidents to the monitoring database; no lakehouse data changes.
"""
import json
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen
from uuid import uuid4


def main():
    values = dict(line.split('=', 1) for line in (Path(__file__).resolve().parents[1] / '.env').read_text().splitlines() if '=' in line and not line.startswith('#'))
    token = values['MONITORING_WEBHOOK_TOKEN']
    endpoint = 'http://localhost:5678/webhook/retail-dbt'
    environment = 'workflow-test-' + uuid4().hex[:12]
    check = 'test.retail.unique_orders_test'
    current = datetime.now(timezone.utc)

    def envelope(index, result=None, artifact=True, exit_code=0):
        timestamp = (current + timedelta(seconds=index)).isoformat()
        run_id = environment + '-' + str(index)
        events = [] if result is None else [{'event_id': run_id + '-event', 'check_id': check,
            'result': result, 'dbt_status': 'fail' if result == 'failed' else 'pass',
            'observed_at': timestamp, 'failure_count': 1 if result == 'failed' else 0}]
        return {'schema_version': 1, 'run_id': run_id, 'environment': environment,
            'started_at': timestamp, 'completed_at': timestamp, 'dbt_exit_code': exit_code,
            'artifact_available': artifact, 'events': events}

    def post(payload, authenticate=True):
        headers = {'Content-Type': 'application/json'}
        if authenticate:
            headers['Authorization'] = 'Bearer ' + token
        request = Request(endpoint, json.dumps(payload).encode(), headers, method='POST')
        with urlopen(request, timeout=20) as response:
            return json.load(response)['result']

    try:
        post(envelope(0), authenticate=False)
        raise AssertionError('unauthenticated request accepted')
    except HTTPError as exc:
        assert exc.code in (401, 403), exc.code
    first = envelope(1, 'failed', exit_code=1)
    assert post(first)['created'] == 1
    assert post(first)['duplicate_run'] is True
    assert post(envelope(2, 'failed', exit_code=1))['repeated'] == 1
    assert post(envelope(3, 'passed'))['resolved'] == 1
    assert post(envelope(4, artifact=False, exit_code=2))['created'] == 1
    assert post(envelope(5))['resolved'] == 1
    assert post(envelope(10, 'failed', exit_code=1))['created'] == 1
    assert post(envelope(9, 'passed'))['resolved'] == 0
    assert post(envelope(11, 'passed'))['resolved'] == 1
    print('Webhook authentication, grouping, duplicate delivery, recovery, stale pass, and missing-artifact incident: passed')
    print('Test environment:', environment)


if __name__ == '__main__':
    main()
