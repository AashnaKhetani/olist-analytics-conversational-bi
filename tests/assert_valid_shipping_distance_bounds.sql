-- Regression guard for Bug #1:
-- Fails if DuckDB _LEAST(1.0, NULL) inflation (20,015 km) or out-of-Brazil GPS
-- outliers leak into fct_order_items. Brazil's max domestic span is ~4,400 km.
select
    order_item_key,
    order_id,
    seller_to_customer_distance_km
from {{ ref('fct_order_items') }}
where seller_to_customer_distance_km is not null
  and (
      seller_to_customer_distance_km < 0
      or seller_to_customer_distance_km > 4500
  )
