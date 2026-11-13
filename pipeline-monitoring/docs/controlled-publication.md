# Controlled publication design

The existing Power BI Desktop report imports `workspace.retail_marts` directly. A sequence of `CREATE OR REPLACE` statements for separate tables can expose a mixed version to a refresh, so this monitoring extension deliberately does not automate a promotion.

Candidate builds are isolated under `workspace.retail_candidate_<id>_raw` and their model schemas. Each validation event includes its candidate ID. The gate accepts evidence only when the run, policy, and candidate ID match, all required checks pass, the evidence is fresh, and no newer validation run exists for that candidate.

An eligible decision is a review input. Before automating a release, introduce immutable complete mart versions, a single atomic serving pointer, and a Power BI refresh account restricted to that pointer. Re-evaluate the gate immediately before moving that pointer, record the approver, and verify after release.

For the portfolio demo, the safe path is failure detection, incident grouping, alert, isolated recovery candidate, validation gate, then a human release plan. Production marts and Power BI data are never modified by the demo.
