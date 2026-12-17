/*
===============================================================================
Model:          stg_order_reviews
Source Table:   raw.olist_order_reviews_dataset
Description:    customer survey responses and scores

Grain:          1 row per review submitted per order
Primary Key:    review_id, order_id (Composite Key)
Uniqueness:     - review_id is NOT unique on its own.
                - order_id is NOT unique on its own (FK).
Foreign Keys:   order_id (-> stg_orders)

Notes:          - A single order can have multiple reviews (e.g., a customer updates their rating).
                - A single review_id can span multiple orders if grouped in one survey.
                - The true unique grain is the combination of review_id + order_id.
===============================================================================
*/

with source as (
    select * from {{ source('olist', 'order_reviews') }}
),

renamed as (
    select
        review_id,
        order_id,
        cast(review_score as integer) as review_score,
        
        -- Trim spaces and handle empty strings, but preserve exact language, casing, and accents
        nullif(trim(review_comment_title), '') as review_comment_title,
        nullif(trim(review_comment_message), '') as review_comment_message,

        -- Interpret naive Brazil local timestamps and store as UTC (TIMESTAMPTZ)
        cast(review_creation_date as timestamp) at time zone 'America/Sao_Paulo' as review_created_at_utc,
        cast(review_answer_timestamp as timestamp) at time zone 'America/Sao_Paulo' as review_answered_at_utc
    from source
)

select * from renamed