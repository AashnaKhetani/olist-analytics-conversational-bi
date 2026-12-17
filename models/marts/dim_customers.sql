{#
===============================================================================
Model:          dim_customers
Layer:          Gold (Marts)
Grain:          1 row per unique person (customer_unique_id, ~96,096 rows)
Primary Key:    customer_unique_id

Business Rules:
- Retains all customers (including canceled-only buyers) to preserve 100%
  referential integrity with fct_orders and fct_order_items.
- Does not expose checkout_customer_id or order_id; Gold fact tables join
  directly on customer_unique_id.
- All lifetime spend (LTV), item counts, repeat flags, and average order spend
  reflect realized (order_status = 'delivered') orders only.
- Acquisition timeline, order counts, average_review_score, and
  has_used_installments evaluate across all placed orders so failed deliveries
  still capture customer detractor scores and checkout behavior.
- Customer geography reflects the address from the customer's most recent order.
===============================================================================
#}

with customers as (
    select * from {{ ref('stg_customers') }}
),

orders as (
    select * from {{ ref('stg_orders') }}
),

order_item_totals as (
    select * from {{ ref('int_order_items_aggregated') }}
),

order_reviews as (
    select * from {{ ref('int_order_reviews_deduped') }}
),

order_payments as (
    select * from {{ ref('int_order_payments_aggregated') }}
),

geolocation as (
    select * from {{ ref('int_geolocation_deduped') }}
),

-- Step 1: Assemble order-grain base (all joins are 1:1 or 1:0..1 on order_id)
customer_orders as (
    select
        c.customer_unique_id,
        c.customer_zip_code,
        c.customer_city,
        c.customer_state,
        o.order_id,
        o.order_status,
        o.order_purchased_at_utc,

        -- Order-level item totals (coalesced to 0 for itemless canceled orders)
        coalesce(oit.order_item_count, 0) as order_item_count,
        coalesce(oit.total_item_price, 0) as total_item_price,
        coalesce(oit.total_item_shipping_fee, 0) as total_item_shipping_fee,
        coalesce(oit.total_order_charge, 0) as order_total_charge,

        -- Experience & payment signals (kept NULL when order has no review/payment)
        r.latest_review_score,
        p.max_installment_count
    from customers as c
    inner join orders as o
        on c.checkout_customer_id = o.checkout_customer_id
    left join order_item_totals as oit
        on o.order_id = oit.order_id
    left join order_reviews as r
        on o.order_id = r.order_id
    left join order_payments as p
        on o.order_id = p.order_id
),

-- Step 2: Pick each customer's most recent known address (1 row per customer_unique_id)
latest_customer_location as (
    select
        customer_unique_id,
        customer_zip_code,
        customer_city,
        customer_state
    from customer_orders
    qualify row_number() over (
        partition by customer_unique_id
        order by order_purchased_at_utc desc, order_id desc
    ) = 1
),

-- Step 3: Aggregate all metrics to 1 row per customer_unique_id
customer_metrics as (
    select
        customer_unique_id,

        -- Order volume (all placed vs. realized delivered)
        count(distinct order_id) as lifetime_order_count,
        count(distinct case when order_status = 'delivered' then order_id end) as lifetime_delivered_order_count,
        count(distinct case when order_status = 'delivered' then order_id end) > 1 as is_repeat_customer,

        -- Purchase timeline across all placed orders (UTC)
        min(order_purchased_at_utc) as first_order_at_utc,
        max(order_purchased_at_utc) as latest_order_at_utc,
        date_diff('day', min(order_purchased_at_utc), max(order_purchased_at_utc)) as first_to_last_order_days,

        -- Realized lifetime volume & spend (delivered orders only, BRL)
        sum(case when order_status = 'delivered' then order_item_count else 0 end) as lifetime_item_count,
        sum(case when order_status = 'delivered' then total_item_price else 0 end) as lifetime_item_spend,
        sum(case when order_status = 'delivered' then total_item_shipping_fee else 0 end) as lifetime_shipping_spend,
        sum(case when order_status = 'delivered' then order_total_charge else 0 end) as lifetime_total_spend,

        -- Experience & payment behavior signals (across all placed orders)
        round(avg(latest_review_score), 2) as average_review_score,
        max(coalesce(max_installment_count, 0)) > 1 as has_used_installments
    from customer_orders
    group by 1
),

-- Step 4: Assemble final Gold dimension (strictly 1 row per customer_unique_id)
final as (
    select
        -- Primary key
        m.customer_unique_id,

        -- Latest customer geography (denormalized from int_geolocation_deduped)
        l.customer_zip_code,
        l.customer_city,
        l.customer_state,
        {{ map_brazil_region('l.customer_state') }} as customer_region_name,
        g.center_latitude as customer_latitude,
        g.center_longitude as customer_longitude,
        (g.center_latitude is not null and g.center_longitude is not null) as has_geolocation_coordinates,

        -- Cohort, spend tier & behavioral flags
        cast(date_trunc('month', m.first_order_at_utc) as date) as acquisition_cohort_month,
        m.is_repeat_customer,
        m.has_used_installments,
        case
            when m.lifetime_delivered_order_count = 0 then 'No Delivered Spend'
            when m.lifetime_total_spend >= 500 then 'High Spend (500+ BRL)'
            when m.lifetime_total_spend >= 150 then 'Mid Spend (150-499 BRL)'
            else 'Low Spend (<150 BRL)'
        end as customer_spend_tier,
        case
            when m.lifetime_delivered_order_count = 0 then 1
            when m.lifetime_total_spend >= 500 then 4
            when m.lifetime_total_spend >= 150 then 3
            else 2
        end as customer_spend_tier_sort_order,

        -- Order volume & timeline
        m.lifetime_order_count,
        m.lifetime_delivered_order_count,
        m.first_order_at_utc,
        m.latest_order_at_utc,
        m.first_to_last_order_days,

        -- Realized lifetime spend (LTV) & average delivered order spend (BRL)
        m.lifetime_item_count,
        m.lifetime_item_spend,
        m.lifetime_shipping_spend,
        m.lifetime_total_spend,
        round(
            m.lifetime_total_spend / nullif(m.lifetime_delivered_order_count, 0),
            2
        ) as average_order_spend,

        -- Customer satisfaction signal (NULL if customer never left a review)
        m.average_review_score
    from customer_metrics as m
    left join latest_customer_location as l
        on m.customer_unique_id = l.customer_unique_id
    left join geolocation as g
        on l.customer_zip_code = g.zip_code
)

select * from final
