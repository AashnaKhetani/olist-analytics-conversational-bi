/*
===============================================================================
Model:          stg_sellers
Source Table:   raw.olist_sellers_dataset
Description:    Seller account ids and 
                their geographic base of operations

Grain:          1 row per unique seller/merchant
Primary Key:    seller_id
Uniqueness:     - seller_id is 100% unique.
Foreign Keys:   None

Notes:          - 1 seller can fulfill multiple products and appear on multiple 
                  different orders
                - Can be used in intermediate models to calculate seller fulfillment 
                  speed against the order delivery timestamps
===============================================================================
*/


with source as (
    select * from {{ source('olist', 'sellers') }}
),

renamed as (
    select
        seller_id,
        {{ clean_string('seller_zip_code_prefix') }} as seller_zip_code,
        {{ clean_string('seller_city', 'lower') }} as seller_city,
        {{ clean_string('seller_state', 'upper') }} as seller_state
    from source
)

select * from renamed