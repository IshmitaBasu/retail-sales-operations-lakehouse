# Monitoring measurement

Run `python pipeline-monitoring/scripts/measure_monitoring.py` from the repository root to read the local monitoring metrics.

The metrics have precise meanings:

| Metric | Calculation | Interpretation |
| --- | --- | --- |
| Incident detection time | Median `received_at - observed_at` for incident events | Time from dbt result creation to monitoring intake; it is not time from an unknown source fault. |
| Duplicate alerts suppressed | Additional failure occurrences grouped on existing incidents | A proxy for avoided duplicate alerts. It does not claim a message was actually suppressed. |
| Correct classifications | Incidents with a non-null category, checked against the four controlled scenarios | Scenario checks establish coverage for duplicate, null, stale, and schema categories; production accuracy needs labelled incidents. |
| Manual triage steps eliminated | One rule-based explanation and owner recorded automatically on new incidents | No claim is made that a human investigation is eliminated. |

The controlled failure scenarios remain the repeatable demonstration: duplicate order, null customer ID, stale data and schema mismatch. They do not send external alerts. The real candidate build demonstrates the recovery side: only complete, fresh, candidate-bound evidence can become eligible for human review.
