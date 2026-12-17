/*
===============================================================================
Model:          stg_orders
Source Table:   raw.olist_orders_dataset
Description:    order headers and timestamp tracking
                for the lifecycle of a purchase (created, shipped, delivered)

Grain:          1 row per unique checkout event
Primary Key:    order_id
Uniqueness:     - order_id is 100% unique
                - checkout_customer_id (raw customer_id) is 100% unique (acts as a 1-to-1 proxy for order_id)
Foreign Keys:   checkout_customer_id (-> stg_customers.checkout_customer_id)

Notes:          - The raw data contains only the final/current status of the order
                  It is not an SCD Type 2 history log of status changes
===============================================================================
*/


with source as (
    select * from {{ source('olist', 'orders') }}
),

renamed as (
    select
        order_id,
        customer_id as checkout_customer_id,
        {{ clean_string('order_status', 'lower') }} as order_status,

        -- Interpret naive local timestamps as Brazil time and standardize to UTC (TIMESTAMPTZ)
        -- The _utc suffix tells the LLM exactly how to handle time-of-day math
        cast(order_purchase_timestamp as timestamp) at time zone 'America/Sao_Paulo' as order_purchased_at_utc,
        cast(order_approved_at as timestamp) at time zone 'America/Sao_Paulo' as order_approved_at_utc,
        
        -- Resolving the "Double Delivered" semantic collision
        cast(order_delivered_carrier_date as timestamp) at time zone 'America/Sao_Paulo' as order_shipped_to_carrier_at_utc,
        cast(order_delivered_customer_date as timestamp) at time zone 'America/Sao_Paulo' as order_delivered_to_customer_at_utc,
        -- The pure calendar date the delivery was estimated to arrive, kept in local Brazil time to prevent UTC midnight-shifting
        cast(order_estimated_delivery_date as date) as order_estimated_delivery_date_brazil_time

    from source 
)

select * from renamed