-- The simulated schema-change case deliberately references a missing column.
with orders as (select 'order-1' as order_id, 'customer-1' as customer_id)
select {% if var('scenario', 'healthy') == 'schema_change' %}missing_customer_id{% else %}customer_id{% endif %}
from orders where false
