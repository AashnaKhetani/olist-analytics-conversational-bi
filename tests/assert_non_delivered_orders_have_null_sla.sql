-- Regression guard for Bug #2:
-- Fails if any non-delivered order (such as canceled orders carrying a stray
-- courier timestamp) populates delivery SLA metrics in either fact table.
select
    'fct_orders' as model_name,
    order_id,
    order_status
from {{ ref('fct_orders') }}
where order_status != 'delivered'
  and (
      actual_delivery_days is not null
      or delivery_delay_days is not null
      or is_delivered_late is not null
  )

union all

select
    'fct_order_items' as model_name,
    order_id,
    order_status
from {{ ref('fct_order_items') }}
where order_status != 'delivered'
  and is_order_delivered_late is not null
