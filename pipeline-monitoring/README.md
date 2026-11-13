# Pipeline monitoring

This extension will monitor the existing Databricks/dbt retail lakehouse. PostgreSQL stores operational incident history; it does not replace Databricks. n8n receives normalized results and coordinates notifications. The existing Power BI report is the business dashboard; a separate Streamlit dashboard will display incidents.

## Phase 1: local foundation

Prerequisites: Docker Desktop with the engine running, and Docker Compose. From this directory in PowerShell:

```powershell
Copy-Item .env.example .env
# Edit .env and replace both placeholder secrets with long random values.
docker compose up -d
docker compose ps
```

Open http://localhost:5678 and complete n8n's initial owner setup. Both services listen on localhost only. PostgreSQL is exposed at `localhost:5433`; from n8n use host `postgres`, port `5432`, and the database credentials from `.env`.

The two named volumes persist database and n8n state. The SQL initialization files run only when the PostgreSQL volume is first created; later schema changes need migrations. Avoid `docker compose down -v` unless you intend to delete all local monitoring data. Changing the encryption key after n8n has stored credentials can make those credentials unreadable.

Stop the services with `docker compose stop`; restart with `docker compose start`. Never commit `.env` or credentials. This is a local development configuration, not a production deployment.

## Implementation phases

1. Local infrastructure and incident schema.
2. dbt result collection and normalized event delivery.
3. n8n incident grouping, lifecycle and notifications.
4. Safe troubleshooting suggestions and a monitoring dashboard.
5. Isolated failure scenarios, publication gate and measurement.

The local workflows record incidents and send email and GitHub issue alerts when their senders are configured and active. Protection of the Power BI report is not implemented. The current Power BI report uses Import mode, so a real publication gate must control both candidate promotion and the report refresh; monitoring by itself cannot guarantee data protection.

## Phase 2: dbt result collector

`scripts/collect_dbt_results.py` runs `dbt test` or `dbt build` using an isolated temporary artifact directory and posts a sanitized JSON envelope to a configured webhook. It includes the run exit code and artifact availability, even when dbt fails before producing results. Skipped and warning results never count as successful rechecks. Raw dbt messages, compiled SQL and row data are not sent. A failed dbt command, missing artifact, or failed webhook delivery results in a nonzero exit code.

The local webhook requires the token stored in this folder's ignored `.env` file. From the repository root in PowerShell:

```powershell
$env:MONITORING_WEBHOOK_URL = 'http://localhost:5678/webhook/retail-dbt'
$env:MONITORING_WEBHOOK_TOKEN = (Get-Content pipeline-monitoring/.env | Where-Object { $_ -like 'MONITORING_WEBHOOK_TOKEN=*' } | Select-Object -First 1).Split('=',2)[1]
python pipeline-monitoring/scripts/collect_dbt_results.py --dbt .venv/Scripts/dbt.exe -- test --profiles-dir .dbt --select source:retail_raw.orders
```

Do not use this command as a publication gate: the gate is not implemented. Source freshness has a separate artifact and is not yet supported by this collector.

## Phase 3: incident intake

The installed n8n workflow receives authenticated requests and calls `ingest_dbt_run` using a parameterized PostgreSQL query. Each run is processed transactionally. An active incident is grouped by environment and dbt check ID; repeated failures increase its count, duplicate run deliveries are ignored, and only a passing result for that check resolves it. A pass older than the latest failure cannot resolve it. If dbt produces no usable artifact, a separate `pipeline.execution` incident is opened; it resolves after a later successful run with a usable artifact.

This classification uses the check ID, so `resource_name` is currently the check ID rather than a manifest-derived model name. It recognizes the synthetic freshness and schema-contract checks by name; actual dbt source-freshness artifacts are not yet ingested.

For an existing PostgreSQL volume, apply the migration from the `pipeline-monitoring` directory:

```powershell
Get-Content -Raw sql/002_ingest.sql | docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -U monitoring -d monitoring
```

The exported workflow is `workflows/dbt-incidents.json`. On a new n8n installation, import it, create Postgres and header-auth credentials in n8n, select them in the nodes, and activate it. The header credential must use `Authorization` as its name and `Bearer <token>` as its value; put the same token in local `.env` as `MONITORING_WEBHOOK_TOKEN`. PostgreSQL uses host `postgres`, port `5432`, and the credentials in `.env`. Keep the webhook bound to localhost for this development setup.

Run `python tests/test_incident_workflow.py` from this directory to send isolated synthetic lifecycle events through the live webhook. These tests leave clearly labeled `workflow-test-*` records in the monitoring database for inspection. Run the collector unit tests from the repository root with `python -m unittest discover -s pipeline-monitoring/tests -v`.

## Phase 4: triage and alert delivery

New incidents receive rule-based, explicitly tentative troubleshooting suggestions and a default `data-team` owner. The owner is a placeholder until routing is configured. The database queues one prospective GitHub issue and one email per incident in `alert_queue`; repeated failures do not add queue entries. Events in `workflow-test-*` environments never enter the external alert queue. Pending queue entries are not notifications.

For an existing PostgreSQL volume, apply the migration and verify it with rolled-back fixtures:

```powershell
Get-Content -Raw sql/003_triage.sql | docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -U monitoring -d monitoring
Get-Content -Raw tests/test_triage.sql | docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -U monitoring -d monitoring
```

The migration applies triage only to new incidents and does not backfill old incidents or send messages. Before enabling a sender in a new installation, configure and test its destination, credentials, routing, handling of resolved queued incidents, and retry behavior.

`scripts/openai_triage.py` is a standalone OpenAI Responses API client, tested with mocked responses. The separate `openai-triage.json` n8n workflow is installed but inactive at the user's request to avoid API charges; it has not been tested against the live API. Automatic AI queueing is disabled unless `alert_settings.ai_enabled` is explicitly set to `true`. Both approaches send only an allowlisted category and sanitized check ID, request structured advisory guidance, and do not execute fixes. AI guidance is stored separately from the rule-based explanation. The AI workflow runs independently of notifications, so email and GitHub alerts can arrive before AI guidance is ready and currently contain rule-based guidance only. API failures retain the rule-based explanation. The API key belongs in n8n's `Retail OpenAI triage` credential, not Git or chat. The configured model is `gpt-4o-mini`; availability depends on the API account.

Apply `sql/006_ai_triage.sql` to an existing database as with the earlier migrations. `tests/test_ai_queue.sql` validates the queue in a rolled-back transaction without calling the API. The workflow attempts each newly queued incident once; a `processing` item after an interruption or a `failed` item requires inspection before a deliberate retry. Test environments prefixed `workflow-test-` do not queue AI requests. API use may incur charges.

### Email sender

The `email-alerts.json` workflow is active in the current local n8n installation. n8n's `Retail alert Gmail` credential holds the SMTP settings; enter the app password directly in n8n, never in Git or chat. The sender and recipient are the address in the database's `alert_settings.email_recipient`. This configuration assumes the same Gmail account is used to send and receive. A new installation requires the workflow to be imported, credentials selected, the recipient configured, and the workflow activated.

For an existing database, apply `sql/004_email_alerts.sql` in the same way as the earlier migrations. The `tests/test_email_queue.sql` test uses a transaction that rolls back its fixtures and sends no messages.

The workflow claims one pending email at a time. It skips incidents already resolved when claimed and records sent or failed attempts. If the process stops after claiming an alert, the alert can remain `sending`; inspect it and confirm whether mail was delivered before manually retrying. A successful SMTP submission followed by a database failure has an ambiguous outcome, so it must not be retried automatically. A resolution that occurs after the claim may still result in an email.

### Monitoring dashboard

The Streamlit dashboard is available at http://localhost:8501 when the Docker services are running. From this directory, run `docker compose up -d --build dashboard` to build and start it. It displays incidents, check history, pipeline runs, alert delivery and grouped repeated failures. Check **Include test incidents** in the sidebar to see the synthetic demonstrations. Data is read-only, filters apply to the selected environment, and Refresh data retrieves current results.

Grouped repeated failures count additional failure occurrences, not confirmed suppressed notifications. The measurement script reports dbt-result intake time, grouping, classification coverage, and automated triage coverage; definitions are in `docs/measurement.md`. Candidate publication status is informational: an eligible result is still not a Power BI release. The dashboard uses the monitoring database credentials and is bound to localhost for development; it has no user authentication and must not be exposed publicly.

### GitHub sender

The `github-alerts.json` workflow is active and was verified with a synthetic issue in the current local n8n installation. It uses the `Retail GitHub issues` n8n credential and the `github_repository` setting in PostgreSQL. The credential needs a token authorized to create issues in the configured repository; store it only in n8n. A new installation requires the workflow to be imported, credentials selected, the repository configured, and the workflow activated.

Apply `sql/005_github_alerts.sql` to an existing monitoring database as with the earlier migrations. `tests/test_github_queue.sql` exercises claim and completion inside a rolled-back transaction and does not create issues. The dispatcher claims one pending alert at a time, skips already resolved incidents, and stores the resulting issue URL. If the status is `sending` or `failed`, inspect GitHub before retrying: an issue may have been created even if the response or the subsequent database update failed. Issue status is not synchronized with incident status. The issue includes the check ID, category and rule-based guidance; repository readers can see that information.

## Phase 5: isolated dbt failure scenarios

`scenarios/dbt_project` contains four dbt tests against synthetic inline SQL fixtures. They execute on the configured Databricks SQL warehouse, but do not read or mutate lakehouse tables. The cases simulate a duplicate order ID, null customer ID, old load timestamp, and a missing column. The freshness scenario is a custom SQL test, not `dbt source freshness` against a real table; the schema scenario simulates an unresolved column, not a modification to a real table.

From the repository root, with the local monitoring services running and Databricks credentials available:

```powershell
.\.venv\Scripts\python.exe pipeline-monitoring/scenarios/run_scenarios.py
```

The runner performs six dbt runs: the duplicate case twice, the other three cases, and a healthy run. It sends results to the authenticated local webhook in the `workflow-test-scenarios` environment and evaluates the demonstration gate. Use `--quick` for a duplicate failure followed by a healthy run. Test environments do not queue email, GitHub or OpenAI requests. In the dashboard, enable **Include test incidents** and select `workflow-test-scenarios` to inspect results.

### Publication decision prototype

The local gate records all check outcomes from newly ingested runs and evaluates configured required checks for a specific environment. The `scenario-demo` policy requires all four synthetic checks; it blocks failed or incomplete runs, missing or inconclusive checks, stale evidence and runs superseded by a newer run. Each evaluation is recorded and shown on the dashboard. Historical runs ingested before this migration lack complete check evidence and therefore cannot qualify.

For an existing database, apply `sql/007_gate.sql` first, then reapply `sql/002_ingest.sql` so new results are retained. `tests/test_gate.sql` exercises policy decisions inside a rolled-back transaction; `tests/test_gate_integration.py` sends isolated synthetic runs through the local webhook. The project has no configured production policy, candidate-to-publication binding, controlled promotion, or Power BI refresh automation. **An eligible demo decision is not permission to publish**, and it may become stale immediately if another run begins. The Power BI Desktop report can still be refreshed manually and is not protected by this prototype.

### Candidate source isolation

`scripts/prepare_candidate.py` creates a new `workspace.retail_candidate_<12 hex>_raw` schema and deep-clones each of the five synthetic source tables into it. The dbt source configuration accepts `retail_source_schema` as an override; its default remains `retail_raw`. The preparation macro refuses targets outside the expected candidate naming pattern and catalog and does not overwrite existing tables. The script derives a temporary dbt profile from the ignored local profile and removes the temporary files when it exits.

Run from the project root with the existing Databricks profile and warehouse available:

```powershell
.\.venv\Scripts\python.exe pipeline-monitoring/scripts/prepare_candidate.py
.\.venv\Scripts\python.exe pipeline-monitoring/scripts/prepare_candidate.py --verify retail_candidate_<12-hex-id>
```

The five clones are created sequentially, not as a cross-table atomic snapshot; concurrent source updates can therefore produce an inconsistent candidate and must be controlled or detected before publication. Failed runs may leave partial candidate schemas. The script never automatically drops them. Candidate model builds and candidate-bound required-check policies are implemented. The current Power BI report still reads `workspace.retail_marts` directly, so a controlled promotion mechanism and Power BI refresh control remain deliberately unavailable.

### Candidate build and validation

Build only against a prepared candidate. The build excludes seeds, reads the candidate raw schema, writes models only into candidate schemas, and includes the immutable candidate identifier in the monitoring event.

```powershell
$env:MONITORING_WEBHOOK_URL = 'http://localhost:5678/webhook/retail-dbt'
$env:MONITORING_WEBHOOK_TOKEN = (Get-Content pipeline-monitoring/.env | Where-Object { $_ -like 'MONITORING_WEBHOOK_TOKEN=*' } | Select-Object -First 1).Split('=',2)[1]
.\.venv\Scripts\python.exe pipeline-monitoring/scripts/build_candidate.py retail_candidate_<12-hex-id>
```

The collector prints a run UUID. Register and evaluate that exact run with `evaluate_candidate.py <candidate-id> <run-uuid>`. Its policy requires every check emitted by the dbt build. The command only records `blocked` or `eligible`; it does not publish. The controlled publication design is documented in [docs/controlled-publication.md](docs/controlled-publication.md).

### Measurement

Read the local portfolio metrics with `python pipeline-monitoring/scripts/measure_monitoring.py`. The definitions and limits are in [docs/measurement.md](docs/measurement.md). In particular, intake latency starts when dbt emits a result; the system cannot measure when an unknown source fault began.

### n8n execution failures

`workflows/n8n-error-audit.json` uses n8n's Error Trigger to record failed workflow executions in `n8n_workflow_errors`. In the current local installation it is active and attached to the intake, email, and GitHub workflows. It records failures locally and does not retry or send duplicate notifications automatically. Apply `sql/009_n8n_errors.sql` to existing databases before activating it.
