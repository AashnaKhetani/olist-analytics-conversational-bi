{#
Grain: 1 row per line item (order_id + order_item_id, 112,650 rows).

Pushes order header attributes down to the line-itemlevel 
(the standard Kimball pattern for multi-fact star schemas) and joins 
int_geolocation_deduped twice to calculate seller-to-customer shipping 
distance in kilometers using the Haversine formula
—without needing any external DuckDB spatial extensions.
#}

{{ config(materialized='table') }}
-- with its five joins and Haversine distance math across 112k rows materializing 
--them as physical tables lets the Gold marts read pre-computed results directly.

with order_items as (
    select * from {{ ref('stg_order_items') }}
),

orders as (
    select * from {{ ref('stg_orders') }}
),

customers as (
    select * from {{ ref('stg_customers') }}
),

sellers as (
    select * from {{ ref('stg_sellers') }}
),

geolocation as (
    select * from {{ ref('int_geolocation_deduped') }}
),

enriched as (
    select
        -- Primary & foreign keys
        oi.order_id,
        oi.order_item_id,
        oi.product_id,
        oi.seller_id,
        o.checkout_customer_id,
        c.customer_unique_id,

        -- Order header & carrier-handoff context
        o.order_status,
        o.order_purchased_at_utc,
        oi.seller_ship_to_carrier_deadline_at_utc,
        o.order_shipped_to_carrier_at_utc,
        o.order_delivered_to_customer_at_utc,
        o.order_estimated_delivery_date_brazil_time,

        -- Line-item financials
        oi.item_price,
        oi.item_shipping_fee,
        oi.item_price + oi.item_shipping_fee as total_item_charge,

        -- Logistics & geographic comparison
        s.seller_city,
        s.seller_state,
        c.customer_city,
        c.customer_state,
        s.seller_state = c.customer_state as is_seller_customer_same_state,

        -- Haversine great-circle distance (km) between seller and customer zip centroids
        -- Returns NULL cleanly if either zip prefix is missing from the geolocation table
        case
            when seller_geo.center_latitude is not null
            and seller_geo.center_longitude is not null
            and cust_geo.center_latitude is not null
            and cust_geo.center_longitude is not null
            then round(
                2 * 6371.0 * asin(
                    sqrt(
                        least(
                            1.0,
                            power(sin(radians(cust_geo.center_latitude - seller_geo.center_latitude) / 2), 2)
                            + cos(radians(seller_geo.center_latitude))
                            * cos(radians(cust_geo.center_latitude))
                            * power(sin(radians(cust_geo.center_longitude - seller_geo.center_longitude) / 2), 2)
                        )
                    )
                ),
                2
            )
            else null
        end as seller_to_customer_distance_km

    from order_items as oi
    inner join orders as o
        on oi.order_id = o.order_id
    left join customers as c
        on o.checkout_customer_id = c.checkout_customer_id
    left join sellers as s
        on oi.seller_id = s.seller_id
    left join geolocation as seller_geo
        on s.seller_zip_code = seller_geo.zip_code
    left join geolocation as cust_geo
        on c.customer_zip_code = cust_geo.zip_code
)

select * from enriched