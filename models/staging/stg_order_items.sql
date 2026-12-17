/*
===============================================================================
Model:          stg_order_items
Source Table:   raw.olist_order_items_dataset
Description:    Individual line items for each order, 
                along with product, seller, pricing and freight details

Grain:          1 row per physical item sold in an order
Primary Key:    order_id, order_item_id (Composite Key)
Uniqueness:     - order_id is NOT unique (an order can have multiple items)
                - order_item_id is NOT unique across the table
                - product_id is NOT unique (same product bought in many orders)
Foreign Keys:   order_id (-> stg_orders)
                product_id (-> stg_products)
                seller_id (-> stg_sellers)

Notes:          - order_item_id is a sequential counter per order (1, 2, 3...) 
                  representing the number of items in the cart. It does not map 
                  to unique product ids
===============================================================================
*/


with source as (
    select * from {{ source('olist', 'order_items') }}
),

renamed as (
    select
        order_id,
        cast(order_item_id as integer) as order_item_id,
        product_id,
        seller_id,
        cast(price as decimal(10, 2)) as item_price,
        cast(freight_value as decimal(10, 2)) as item_shipping_fee,

        -- Interpret naive Brazil dispatch deadline and store as UTC (TIMESTAMPTZ)
        cast(shipping_limit_date as timestamp) at time zone 'America/Sao_Paulo' as seller_ship_to_carrier_deadline_at_utc

    from source
)

select * from renamed