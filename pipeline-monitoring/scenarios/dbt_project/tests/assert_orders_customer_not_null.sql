with orders as (
    select 'order-1' as order_id, 'customer-1' as customer_id
    union all
    select 'order-2' as order_id, {% if var('scenario', 'healthy') == 'null_customer' %}cast(null as string){% else %}'customer-2'{% endif %} as customer_id
)
select order_id from orders where customer_id is null
