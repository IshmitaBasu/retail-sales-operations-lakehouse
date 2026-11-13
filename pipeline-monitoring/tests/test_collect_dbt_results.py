import importlib.util
import json
import sys
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("collector", Path(__file__).resolve().parents[1] / "scripts" / "collect_dbt_results.py")
collector = importlib.util.module_from_spec(spec)
spec.loader.exec_module(collector)


class CollectorTests(unittest.TestCase):
    def test_results_are_sanitized_and_skips_do_not_resolve(self):
        artifact = {"results": [
            {"unique_id": "test.orders.unique", "status": "fail", "failures": 3, "message": "secret row data"},
            {"unique_id": "test.orders.null", "status": "pass"},
            {"unique_id": "test.orders.skipped", "status": "skipped"},
            {"unique_id": "test.orders.warning", "status": "warn"},
        ]}
        events = collector.events_from_artifact(artifact, "run-1", "dev", "2026-01-01T00:00:00Z")
        self.assertEqual([e["result"] for e in events], ["failed", "passed"])
        self.assertEqual(events[0]["failure_count"], 3)
        self.assertNotIn("secret", str(events))
        self.assertEqual(events, collector.events_from_artifact(artifact, "run-1", "dev", "2026-01-01T00:00:00Z"))

    def test_missing_artifact_is_reported_and_fails_run(self):
        received = []

        class Response:
            status = 200
            def __enter__(self):
                return self
            def __exit__(self, *args):
                pass

        def receive(request, timeout):
            received.append(json.loads(request.data))
            return Response()

        with patch.object(sys, "argv", ["collector", "--webhook", "http://localhost/test", "--", "test"]), \
             patch.object(collector.subprocess, "run", return_value=type("Result", (), {"returncode": 1})()), \
             patch.object(collector, "urlopen", side_effect=receive):
            self.assertEqual(collector.main(), 1)
        self.assertFalse(received[0]["artifact_available"])
        self.assertEqual(received[0]["dbt_exit_code"], 1)
        self.assertEqual(received[0]["events"], [])

    def test_delivery_failure_fails_even_if_dbt_succeeded(self):
        def run(command, check):
            target = Path(command[command.index("--target-path") + 1])
            (target / "run_results.json").write_text('{"results": []}', encoding="utf-8")
            return type("Result", (), {"returncode": 0})()

        with patch.object(sys, "argv", ["collector", "--webhook", "http://localhost/test", "--", "test"]), \
             patch.object(collector.subprocess, "run", side_effect=run), \
             patch.object(collector, "urlopen", side_effect=OSError("offline")):
            self.assertEqual(collector.main(), 1)

    def test_real_http_delivery_of_failure_envelope(self):
        received = []

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                received.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
                self.send_response(200)
                self.end_headers()

            def log_message(self, *args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()

        def run(command, check):
            target = Path(command[command.index("--target-path") + 1])
            (target / "run_results.json").write_text(json.dumps({"results": [
                {"unique_id": "test.orders.unique", "status": "fail", "failures": 2}
            ]}), encoding="utf-8")
            return type("Result", (), {"returncode": 1})()

        try:
            url = f"http://127.0.0.1:{server.server_port}/events"
            with patch.object(sys, "argv", ["collector", "--webhook", url, "--", "test"]), \
                 patch.object(collector.subprocess, "run", side_effect=run):
                self.assertEqual(collector.main(), 1)
            self.assertEqual(received[0]["events"][0]["result"], "failed")
            self.assertEqual(received[0]["dbt_exit_code"], 1)
        finally:
            server.shutdown()
            server.server_close()
            thread.join()


if __name__ == "__main__":
    unittest.main()
