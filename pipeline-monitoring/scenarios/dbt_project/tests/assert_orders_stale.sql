-- Synthetic source freshness: timestamps are relative to each execution.
with source_table as (
    select {% if var('scenario', 'healthy') == 'stale_orders' %}current_timestamp() - interval 48 hours{% else %}current_timestamp(){% endif %} as loaded_at
)
select max(loaded_at) as last_loaded_at from source_table
having max(loaded_at) < current_timestamp() - interval 24 hours
