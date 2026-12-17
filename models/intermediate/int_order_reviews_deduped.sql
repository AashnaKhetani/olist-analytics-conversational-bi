/*
===============================================================================
Model:          int_order_reviews_deduped
Source Models:  stg_order_reviews
Description:    Deduplicated reviews table keeping only the final review per order 
                to capture the customer's ultimate satisfaction score.

Grain:          1 row per order
Primary Key:    order_id
Uniqueness:     - order_id is 100% unique.
                - review_id is NOT unique (a single survey can cover multiple 
                  orders simultaneously).
Foreign Keys:   order_id (-> stg_orders)

Notes:          - Resolves the many-to-many relationship in the raw reviews data 
                  by filtering for a window function (_row_number() over 
                  partition by order_id order by review_answered_at_utc desc).
                - Guarantees no fan-out when joining customer sentiment to fct_orders.
===============================================================================
*/

with reviews as (
    select * from {{ ref('stg_order_reviews') }}
),

review_history as (
    select
        *,
        -- Capture the very first score the customer submitted
        first_value(review_score) over (
            partition by order_id 
            order by review_answered_at_utc asc, review_id asc
        ) as first_review_score,

        -- Count the total number of reviews submitted for this specific order
        count(review_id) over (
            partition by order_id
        ) as total_reviews_for_order
    from reviews
),

deduped as (
    select 
        review_id,
        order_id,
        review_score as latest_review_score,
        review_comment_title as latest_review_comment_title,
        review_comment_message as latest_review_comment_message,
        review_answered_at_utc as latest_review_answered_at_utc,

        -- The single, clean Boolean flag
        total_reviews_for_order > 1 as has_multiple_reviews,
        
        -- The categorical dimension for easy Tableau slicing/coloring
        case 
            when total_reviews_for_order = 1 then 'Single Review'
            when review_score > first_review_score then 'Increased'
            when review_score < first_review_score then 'Decreased'
            else 'Unchanged'
        end as review_score_trend

    from review_history
    -- Keep exactly one row per order_id, prioritizing the most recently submitted review
    qualify row_number() over (
        partition by order_id 
        order by review_answered_at_utc desc, review_id desc
    ) = 1
)

select * from deduped
