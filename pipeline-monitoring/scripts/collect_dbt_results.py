"""Run dbt and deliver sanitized results to the monitoring webhook.

Each invocation gets a fresh target directory so a failed command cannot reuse
an earlier artifact. No dbt messages, SQL, or row values leave this process.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import uuid
from datetime import datetime, timezone
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen


def now() -> str:
    return datetime.now(timezone.utc).isoformat()


def events_from_artifact(artifact: dict, run_id: str, environment: str, observed_at: str) -> list[dict]:
    events = []
    for item in artifact.get("results", []):
        check_id = item.get("unique_id")
        status = str(item.get("status", "")).lower()
        # Skips and warnings cannot establish either failure or recovery.
        if not isinstance(check_id, str) or status not in {"pass", "success", "fail", "error"}:
            continue
        events.append({
            "event_id": str(uuid.uuid5(uuid.NAMESPACE_URL, f"{run_id}:{check_id}")),
            "run_id": run_id,
            "environment": environment,
            "check_id": check_id,
            "result": "passed" if status in {"pass", "success"} else "failed",
            "observed_at": observed_at,
            "dbt_status": status,
            "failure_count": item.get("failures"),
        })
    return events


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dbt", default="dbt", help="Path to dbt executable")
    parser.add_argument("--project-dir", default=str(Path(__file__).resolve().parents[2]))
    parser.add_argument("--environment", default="development")
    parser.add_argument("--candidate-id", help="Immutable candidate identifier; required for candidate gate evidence")
    parser.add_argument("--webhook", default=os.getenv("MONITORING_WEBHOOK_URL"))
    parser.add_argument("dbt_args", nargs=argparse.REMAINDER, help="dbt arguments after --, e.g. test --select source:retail_raw.orders")
    args = parser.parse_args()
    dbt_args = args.dbt_args[1:] if args.dbt_args[:1] == ["--"] else args.dbt_args
    if not dbt_args or dbt_args[0] not in {"test", "build"}:
        parser.error("provide a dbt test or build command after --")
    if any(x == "--target-path" or x.startswith("--target-path=") for x in dbt_args):
        parser.error("--target-path is managed by this runner")
    if not args.webhook:
        parser.error("set MONITORING_WEBHOOK_URL or supply --webhook")

    run_id, started_at = str(uuid.uuid4()), now()
    with tempfile.TemporaryDirectory(prefix="retail-dbt-monitor-") as target:
        try:
            result = subprocess.run([args.dbt, *dbt_args, "--project-dir", args.project_dir, "--target-path", target], check=False)
            exit_code = result.returncode
        except OSError as exc:
            print(f"Could not start dbt: {type(exc).__name__}", file=sys.stderr)
            exit_code = 1
        completed_at = now()
        artifact_path = Path(target) / "run_results.json"
        try:
            artifact = json.loads(artifact_path.read_text(encoding="utf-8"))
            if not isinstance(artifact.get("results"), list):
                raise ValueError("results missing")
            events = events_from_artifact(artifact, run_id, args.environment, completed_at)
            artifact_available = True
        except (OSError, ValueError, AttributeError):
            events, artifact_available = [], False

    payload = {"schema_version": 1, "run_id": run_id, "environment": args.environment,
               "started_at": started_at, "completed_at": completed_at, "dbt_exit_code": exit_code,
               "artifact_available": artifact_available, "events": events}
    if args.candidate_id:
        payload["candidate_id"] = args.candidate_id
    headers = {"Content-Type": "application/json"}
    token = os.getenv("MONITORING_WEBHOOK_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    request = Request(args.webhook, data=json.dumps(payload).encode(), headers=headers, method="POST")
    try:
        with urlopen(request, timeout=15) as response:
            if not 200 <= response.status < 300:
                raise RuntimeError(f"HTTP {response.status}")
    except (HTTPError, URLError, OSError, RuntimeError) as exc:
        print(f"Monitoring delivery failed: {type(exc).__name__}; run {run_id}", file=sys.stderr)
        return 1
    print(f"Monitoring event delivered for run {run_id} ({len(events)} results).")
    return 0 if exit_code == 0 and artifact_available else 1


if __name__ == "__main__":
    sys.exit(main())
