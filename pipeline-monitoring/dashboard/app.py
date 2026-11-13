"""Local read-only operations dashboard for the retail pipeline."""
import os

import pandas as pd
import psycopg
from psycopg.rows import dict_row
import streamlit as st

st.set_page_config(page_title="Retail pipeline monitor", page_icon="📊", layout="wide")


def fetch(sql, params=()):
    with psycopg.connect(host=os.environ['POSTGRES_HOST'], port=int(os.environ.get('POSTGRES_PORT', '5432')),
                         dbname=os.environ['POSTGRES_DB'], user=os.environ['POSTGRES_USER'],
                         password=os.environ['POSTGRES_PASSWORD'], connect_timeout=5,
                         options='-c default_transaction_read_only=on -c statement_timeout=5000', row_factory=dict_row) as conn:
        return conn.execute(sql, params).fetchall()


st.title('Retail pipeline monitor')
st.caption('Incident history and alert delivery · Local development')
st.info('Candidate gates validate isolated dbt evidence. Publication remains human-reviewed because the current Power BI model reads multi-table marts directly.')

try:
    environments = [r['environment'] for r in fetch('SELECT environment FROM incidents UNION SELECT environment FROM pipeline_runs ORDER BY environment')]
except Exception:
    st.error('Could not connect to the monitoring database. Check that PostgreSQL is running and configured.')
    st.stop()

with st.sidebar:
    st.header('Filters')
    environment = st.selectbox('Environment', ['All environments', *environments])
    include_test = st.checkbox('Include test incidents', value=False)
    st.caption('Test environments contain simulated incidents and are excluded by default.')
    if st.button('Refresh data'):
        st.rerun()

where = "(%s = 'All environments' OR environment = %s) AND (%s OR (environment NOT LIKE '%%test%%'))"
params = (environment, environment, include_test)

try:
    incidents = fetch(f'''SELECT id, environment, check_id, category, severity, status, owner,
                            first_seen_at, last_seen_at, occurrence_count, resolved_at,
                            github_issue_url, explanation, ai_guidance
                          FROM incidents WHERE {where} ORDER BY last_seen_at DESC LIMIT 500''', params)
    runs = fetch(f'''SELECT run_id, environment, candidate_id, started_at, completed_at, status, publication_status,
                     (SELECT d.decision FROM gate_decisions d WHERE d.run_id=pipeline_runs.run_id ORDER BY d.evaluated_at DESC,d.id DESC LIMIT 1) AS gate_decision,
                     (SELECT d.reason FROM gate_decisions d WHERE d.run_id=pipeline_runs.run_id ORDER BY d.evaluated_at DESC,d.id DESC LIMIT 1) AS gate_reason
                     FROM pipeline_runs WHERE {where} ORDER BY started_at DESC LIMIT 100''', params)
    metrics = fetch(f'''SELECT count(*) FILTER (WHERE status IN ('open','investigating')) AS active,
                              count(*) FILTER (WHERE status = 'resolved') AS resolved,
                              COALESCE(sum(GREATEST(occurrence_count-1,0)),0) AS repeated
                         FROM incidents WHERE {where}''', params)[0]
    delivery = fetch(f'''SELECT n.channel, n.outcome, count(*) AS count FROM notifications n
                         JOIN incidents i ON i.id = n.incident_id
                         WHERE (%s = 'All environments' OR i.environment = %s)
                           AND (%s OR i.environment NOT LIKE '%%test%%')
                         GROUP BY n.channel, n.outcome ORDER BY n.channel, n.outcome''', params)
except Exception:
    st.error('Could not load monitoring data. Check that all database migrations have been applied.')
    st.stop()

a, b, c = st.columns(3)
a.metric('Active incidents', metrics['active'])
b.metric('Resolved incidents', metrics['resolved'])
c.metric('Repeated failures grouped', metrics['repeated'], help='Sum of additional failure occurrences attached to incidents. This is not a count of confirmed suppressed messages.')
st.caption('Counts use all matching incidents. Tables show the most recent 500 incidents and 100 runs.')

incident_tab, run_tab, alert_tab, candidate_tab = st.tabs(['Incidents', 'Pipeline runs', 'Alert delivery', 'Candidates'])
with incident_tab:
    if not incidents:
        st.info('No incidents match these filters. Enable test incidents to explore the demonstration data.')
    else:
        frame = pd.DataFrame(incidents)
        st.dataframe(frame[['id', 'environment', 'status', 'category', 'check_id', 'occurrence_count', 'first_seen_at', 'last_seen_at']], hide_index=True, width='stretch')
        selected_id = st.selectbox('Inspect incident', [row['id'] for row in incidents], format_func=lambda value: next(f"#{row['id']} · {row['check_id']}" for row in incidents if row['id'] == value))
        selected = next(row for row in incidents if row['id'] == selected_id)
        st.subheader(f"Incident #{selected_id}")
        st.write(f"**Status:** {selected['status']}  ·  **Owner:** {selected['owner'] or 'Unassigned'}  ·  **Severity:** {selected['severity']}")
        st.write('**Suggested investigation:**', selected['explanation'] or 'No guidance recorded.')
        if selected['ai_guidance']:
            st.write('**Optional AI guidance:**', selected['ai_guidance'])
        if selected['github_issue_url']:
            st.link_button('Open GitHub issue', selected['github_issue_url'])
        events = fetch('SELECT observed_at, received_at, result, run_id, details FROM incident_events WHERE incident_id=%s ORDER BY observed_at DESC LIMIT 100', (selected_id,))
        st.markdown('**Check history**')
        st.dataframe(pd.DataFrame(events), hide_index=True, width='stretch') if events else st.caption('No check events recorded for this manually created incident.')

with run_tab:
    if runs:
        st.dataframe(pd.DataFrame(runs), hide_index=True, width='stretch')
    else:
        st.info('No pipeline runs match these filters.')
    st.caption('Gate decisions assess configured evidence; they do not publish data or control Power BI refresh. Run timestamps do not measure when a fault was introduced.')

with alert_tab:
    if delivery:
        st.dataframe(pd.DataFrame(delivery), hide_index=True, width='stretch')
    else:
        st.info('No alert attempts match these filters.')
    st.caption('A sent email indicates SMTP acceptance, not confirmed inbox delivery. Check n8n and the queue for pending or interrupted attempts.')

with candidate_tab:
    candidates = fetch('''SELECT c.candidate_id, c.source_schema, c.model_schema, c.status, c.created_at, c.dbt_run_id,
                           d.decision AS latest_gate, d.reason AS gate_reason
                           FROM candidate_builds c LEFT JOIN LATERAL
                             (SELECT decision, reason FROM gate_decisions WHERE run_id=c.dbt_run_id ORDER BY evaluated_at DESC, id DESC LIMIT 1) d ON true
                           ORDER BY c.created_at DESC LIMIT 100''')
    if candidates:
        st.dataframe(pd.DataFrame(candidates), hide_index=True, width='stretch')
    else:
        st.info('No isolated candidate builds have been registered yet.')
    st.caption('Eligible candidates are review inputs, not published data. No candidate is automatically promoted or used for a Power BI refresh.')
