/*
===============================================================================
Model:          int_order_items_aggregated
Source Models:  stg_order_items
Description:    Aggregated order items table summing product and freight 
                values, and counting items, products, and sellers at the order grain.

Grain:          1 row per order
Primary Key:    order_id
Uniqueness:     - order_id is 100% unique post-aggregation.
Foreign Keys:   order_id (-> stg_orders)

Notes:          - Resolves line-item fan-out. The raw items table has multiple 
                  rows per order (one for each physical item in the cart).
                - Pre-aggregate Order Items
                  A customer can buy 3 items in one cart. This rolls the line items up to calculate 
                  the total item revenue, total freight, and item counts per order
===============================================================================
*/

with items as (
    select * from {{ ref('stg_order_items') }}
),

aggregated as (
    select
        order_id,
        count(order_item_id) as order_item_count,
        count(distinct product_id) as distinct_product_count,
        count(distinct seller_id) as distinct_seller_count,
        sum(item_price) as total_item_price,
        sum(item_shipping_fee) as total_item_shipping_fee,
        sum(item_price) + sum(item_shipping_fee) as total_order_charge
    from items
    group by 1
)

select * from aggregated