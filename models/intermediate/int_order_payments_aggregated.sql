/*
===============================================================================
Model:          int_order_payments_aggregated
Source Models:  stg_order_payments
Description:    Aggregated payments table summing total transaction value and 
                counting installment sequences at the order grain, enriched with 
                BI insight columns 

Grain:          1 row per order
Primary Key:    order_id
Uniqueness:     - order_id is 100% unique post-aggregation.
Foreign Keys:   order_id (-> stg_orders)

Notes:          - Fixes the raw data fan-out caused by multi-payment checkouts 
                  (e.g., voucher + credit card split).
                - By picking payment type that paid the highest BRL value on the order
                  & rolling up _SUM(payment_value) for each order this model ensures revenue 
                  is safely standardized before joining to the core fct_orders model.
===============================================================================
*/

{{ config(materialized='table') }}

with payments as (
    select
        order_id,
        payment_type_sequence,
        coalesce(payment_type, 'unknown') as payment_type,
        payment_installments,
        payment_amount
    from {{ ref('stg_order_payments') }}
),


-- Step 1: Sum amounts per payment type within each order (fixes stacked vouchers)
payment_type_totals as (
    select
        order_id,
        payment_type,
        sum(payment_amount) as payment_type_amount
    from payments
    group by 1, 2
),

-- Step 2: Pick the single highest-paying method per order (ties broken alphabetically)
primary_payment as (
    select
        order_id,
        payment_type as primary_payment_type
    from payment_type_totals
    qualify row_number() over (
        partition by order_id
        order by payment_type_amount desc, payment_type asc
    ) = 1
),

-- Step 3: Aggregate all order-level payment metrics, counts, and capital float flag
aggregated as (
    select
        order_id,

        -- Payment counts & split flags
        count(payment_type_sequence) as payment_transaction_count,
        count(distinct payment_type) as distinct_payment_type_count,
        count(payment_type_sequence) > 1 as is_split_payment,
        string_agg(distinct payment_type, ', ' order by payment_type) as payment_types_used,

        -- Settled order payment totals (BRL)
        sum(payment_amount) as order_total_payment_amount,
        sum(case when payment_type = 'credit_card' then payment_amount else 0 end) as credit_card_payment_amount,

        -- Installment & working capital metrics
        max(payment_installments) as max_installment_count,
        max(case when payment_type = 'credit_card' then payment_installments else 0 end) > 1 as requires_capital_float
    from payments
    group by 1
),

-- Step 4: Combine aggregated metrics with primary_payment_type and BI installment buckets
enriched as (
    select
        a.order_id,
        a.payment_transaction_count,
        a.distinct_payment_type_count,
        a.is_split_payment,
        p.primary_payment_type,
        a.payment_types_used,
        a.order_total_payment_amount,
        a.credit_card_payment_amount,
        a.max_installment_count,
        a.requires_capital_float,

        -- Human-readable bucket for Tableau charts & RAG grouping
        case
            when a.max_installment_count is null then 'Unknown'
            when a.max_installment_count <= 1 then '1x (Pay in Full)'
            when a.max_installment_count between 2 and 3 then '2-3x (Low)'
            when a.max_installment_count between 4 and 6 then '4-6x (Medium)'
            when a.max_installment_count between 7 and 12 then '7-12x (High)'
            when a.max_installment_count >= 13 then '13x+ (Extended)'
        end as installment_bracket,

        -- Numeric helper so Tableau sorts '13x+' at the end instead of after '1x'
        case
            when a.max_installment_count <= 1 then 1
            when a.max_installment_count between 2 and 3 then 2
            when a.max_installment_count between 4 and 6 then 3
            when a.max_installment_count between 7 and 12 then 4
            when a.max_installment_count >= 13 then 5
            else 99
        end as installment_bracket_sort_order
    from aggregated as a
    left join primary_payment as p
        on a.order_id = p.order_id
)

select * from enriched

