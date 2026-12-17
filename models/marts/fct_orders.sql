{#
===============================================================================
Model:          fct_orders
Layer:          Gold (Marts)
Grain:          1 row per unique order_id (~99,441 rows)
Primary Key:    order_id
Summary:        Core order-header fact table combining order lifecycle timestamps,
                delivery SLA metrics, pre-aggregated item & payment totals, and
                deduplicated customer reviews without row fan-out.

Why this model is built this way:
1. Zero Fan-Out Multi-Source Star Fact:
   Joins 5 upstream models at strict 1:1 grain (stg_orders, stg_customers,
   int_order_items_aggregated, int_order_payments_aggregated, and
   int_order_reviews_deduped). Pre-aggregating items, payments, and reviews in
   Silver prevents row multiplication on multi-item (~13%), split-payment
   (~3%), and multi-review (~0.8%) orders.
2. Customer Key Resolution (dim_customers Link):
   Raw orders link to checkout_customer_id (1 per checkout). Joining stg_customers
   1:1 resolves customer_unique_id so fct_orders links cleanly to dim_customers
   and prevents LLMs from miscounting unique people via checkout_customer_id.
3. Timezone-Aligned SLA Math (UTC vs. America/Sao_Paulo):
   order_estimated_delivery_date_brazil_time is a local Brazil DATE, while
   delivery timestamps are UTC. Casting UTC timestamps to America/Sao_Paulo
   dates before running _date_diff() prevents evening deliveries (9 PM–11:59 PM
   BRT) from shifting into the next UTC day and falsely flagging as 1 day late.
4. Tableau & RAG Routing Guardrail:
   Owns order counts, payment splits/installments, delivery SLAs, and customer
   reviews. Product and seller revenue live exclusively on fct_order_items—
   connected in Tableau via Logical Relationships ("Noodle") on order_id, never
   a flat physical join.
===============================================================================
#}

with orders as (
    select * from {{ ref('stg_orders') }}
),

-- Strict 1:1 lookup to resolve customer_unique_id for dim_customers FK
customers as (
    select
        checkout_customer_id,
        customer_unique_id
    from {{ ref('stg_customers') }}
),

-- All three intermediate models below are pre-aggregated to 1 row per order_id
order_items as (
    select * from {{ ref('int_order_items_aggregated') }}
),

order_payments as (
    select * from {{ ref('int_order_payments_aggregated') }}
),

order_reviews as (
    select * from {{ ref('int_order_reviews_deduped') }}
),

final as (
    select
        -- Primary key & foreign key to dim_customers
        o.order_id,
        c.customer_unique_id,

        -- Order lifecycle status & realized-revenue guardrail
        o.order_status,
        (o.order_status = 'delivered') as is_delivered_order,

        -- Order lifecycle timestamps (UTC) + local Brazil purchase date for daily BI slicing
        o.order_purchased_at_utc,
        cast(o.order_purchased_at_utc at time zone 'America/Sao_Paulo' as date) as order_purchased_date_brazil_time,
        o.order_approved_at_utc,
        o.order_shipped_to_carrier_at_utc,
        o.order_delivered_to_customer_at_utc,
        o.order_estimated_delivery_date_brazil_time,

        -- Delivery SLA performance (all dates aligned to America/Sao_Paulo; positive delay = late)
        date_diff(
            'day',
            cast(o.order_purchased_at_utc at time zone 'America/Sao_Paulo' as date),
            cast(o.order_delivered_to_customer_at_utc at time zone 'America/Sao_Paulo' as date)
        ) as actual_delivery_days,
        date_diff(
            'day',
            cast(o.order_purchased_at_utc at time zone 'America/Sao_Paulo' as date),
            o.order_estimated_delivery_date_brazil_time
        ) as estimated_delivery_days,
        date_diff(
            'day',
            o.order_estimated_delivery_date_brazil_time,
            cast(o.order_delivered_to_customer_at_utc at time zone 'America/Sao_Paulo' as date)
        ) as delivery_delay_days,
        case
            when o.order_delivered_to_customer_at_utc is not null
             and o.order_estimated_delivery_date_brazil_time is not null
            then cast(o.order_delivered_to_customer_at_utc at time zone 'America/Sao_Paulo' as date)
                 > o.order_estimated_delivery_date_brazil_time
            else null
        end as is_delivered_late,

        -- Cart composition & order-level charges (BRL, rolled up from int_order_items_aggregated)
        coalesce(oi.order_item_count, 0) as order_item_count,
        coalesce(oi.distinct_product_count, 0) as distinct_product_count,
        coalesce(oi.distinct_seller_count, 0) as distinct_seller_count,
        coalesce(oi.total_item_price, 0) as total_item_price,
        coalesce(oi.total_item_shipping_fee, 0) as total_item_shipping_fee,
        coalesce(oi.total_order_charge, 0) as order_total_charge,

        -- Payment behavior, installments & financial reconciliation (BRL)
        coalesce(op.payment_transaction_count, 0) as payment_transaction_count,
        coalesce(op.distinct_payment_type_count, 0) as distinct_payment_type_count,
        coalesce(op.is_split_payment, false) as is_split_payment,
        coalesce(op.primary_payment_type, 'unknown') as primary_payment_type,
        coalesce(op.payment_types_used, 'unknown') as payment_types_used,
        coalesce(op.order_total_payment_amount, 0) as order_total_payment_amount,
        coalesce(op.credit_card_payment_amount, 0) as credit_card_payment_amount,
        coalesce(op.max_installment_count, 0) as max_installment_count,
        coalesce(op.requires_capital_float, false) as requires_capital_float,
        coalesce(op.installment_bracket, 'Unknown') as installment_bracket,
        coalesce(op.installment_bracket_sort_order, 99) as installment_bracket_sort_order,
        round(
            coalesce(op.order_total_payment_amount, 0) - coalesce(oi.total_order_charge, 0),
            2
        ) as payment_vs_order_charge_diff,

        -- Deduplicated customer review feedback (latest survey per order)
        (r.review_id is not null) as has_review,
        r.review_id,
        r.latest_review_score,
        r.latest_review_comment_title as review_comment_title,
        r.latest_review_comment_message as review_comment_message,
        r.latest_review_answered_at_utc as review_answered_at_utc,
        coalesce(r.has_multiple_reviews, false) as has_multiple_reviews,
        r.review_score_trend
    from orders as o
    left join customers as c
        on o.checkout_customer_id = c.checkout_customer_id
    left join order_items as oi
        on o.order_id = oi.order_id
    left join order_payments as op
        on o.order_id = op.order_id
    left join order_reviews as r
        on o.order_id = r.order_id
)

select * from final