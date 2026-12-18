{#
===============================================================================
Model:          fct_order_items
Layer:          Gold (Marts)
Grain:          1 row per line item: order_id + order_item_id (~112,650 rows)
Primary Key:    order_item_key (surrogate key on order_id + order_item_id)
Summary: Line-item fact table supporting product, category, seller, and
             shipping-distance analysis with direct N:1 joins to dim_products,
             dim_sellers, and dim_customers.

Why this model is built this way:
1. Single Source of Truth for Product & Seller Revenue:
   Because dim_products and dim_sellers are pure, metric-free dimensions,
   fct_order_items is the sole authority for product/category sales, seller
   GMV, and shipping fees—so Tableau date filters recalculate dynamically and
   the LLM never confuses all-time totals with date-filtered revenue.
2. Avoiding the "Average of Ratios" BI Trap:
   Intentionally omits a row-level shipping_to_price_ratio column. Pre-computed
   ratios on a fact table cause Tableau _AVG() and LLMs to compute unweighted
   averages of ratios instead of true weighted _SUM(item_shipping_fee) /
   _SUM(item_price).
3. Seller Dispatch SLA at True Line-Item Grain:
   seller_ship_to_carrier_deadline_at_utc is the only timestamp in Olist at the
   line-item grain. Comparing order_shipped_to_carrier_at_utc against each item's
   carrier handoff deadline lets BI score merchant dispatch reliability directly.
4. Lean Star Schema (No Redundant Dimension Columns):
   Drops checkout_customer_id and raw city/state strings (which live on
   dim_customers and dim_sellers) to prevent SQL column collisions, while
   preserving point-in-time logistics flags (is_seller_customer_same_state,
   is_seller_customer_same_region, seller_to_customer_distance_km).
===============================================================================
#}

with enriched_items as (
    select * from {{ ref('int_order_items_enriched') }}
),

final as (
    select
        -- Single-column surrogate PK (native DuckDB md5; zero external package dependency)
        md5(order_id || '-' || cast(order_item_id as varchar)) as order_item_key,

        -- Composite natural key & degenerate order dimension
        order_id,
        order_item_id,

        -- Foreign keys to Gold dimensions (N:1 joins to dim_products, dim_sellers, dim_customers)
        product_id,
        seller_id,
        customer_unique_id,

        -- Order status, realized-revenue flag & timezone-safe purchase date
        order_status,
        (order_status = 'delivered') as is_delivered_order,
        order_purchased_at_utc,
        cast(order_purchased_at_utc at time zone 'America/Sao_Paulo' as date) as order_purchased_date_brazil_time,

        -- Delivery SLA flag pushed down so Tableau can slice late deliveries by product/seller
        case
            when order_status = 'delivered'
             and order_delivered_to_customer_at_utc is not null
             and order_estimated_delivery_date_brazil_time is not null
            then cast(order_delivered_to_customer_at_utc at time zone 'America/Sao_Paulo' as date)
                 > order_estimated_delivery_date_brazil_time
            else null
        end as is_order_delivered_late,

        -- Additive line-item financials (BRL)
        item_price,
        item_shipping_fee,
        total_item_charge,

        -- Point-in-time seller-to-customer logistics
        is_seller_customer_same_state,
        (
            {{ map_brazil_region('seller_state') }}
            = {{ map_brazil_region('customer_state') }}
        ) as is_seller_customer_same_region,
        seller_to_customer_distance_km,

        -- Seller carrier-handoff SLA (positive delay = missed deadline; negative = shipped early)
        seller_ship_to_carrier_deadline_at_utc,
        order_shipped_to_carrier_at_utc,
        case
            when order_shipped_to_carrier_at_utc is not null
             and seller_ship_to_carrier_deadline_at_utc is not null
            then order_shipped_to_carrier_at_utc <= seller_ship_to_carrier_deadline_at_utc
            else null
        end as is_seller_shipped_on_time,
        round(
            date_diff(
                'hour',
                seller_ship_to_carrier_deadline_at_utc,
                order_shipped_to_carrier_at_utc
            ) / 24.0,
            2
        ) as seller_dispatch_delay_days
    from enriched_items
)

select * from final
