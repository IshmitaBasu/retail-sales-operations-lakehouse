-- An isolated, synthetic test: no production tables are touched.
with orders as (
    select 'order-1' as order_id
    union all
    select {% if var('scenario', 'healthy') == 'duplicate_orders' %}'order-1'{% else %}'order-2'{% endif %} as order_id
)
select order_id, count(*) as row_count from orders group by order_id having count(*) > 1
