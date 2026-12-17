/*
===============================================================================
Model:          stg_customers
Source Table:   raw.olist_customers_dataset
Description:    Customer geographic and shipping 
                data at the exact time of purchase.

Grain:          1 row per transaction checkout snapshot
Primary Key:    checkout_customer_id (raw customer_id, generated every time checkout happens)
Uniqueness:     - checkout_customer_id is 100% unique.
                - customer_unique_id is NOT unique - tied to the real customer (the same 
                  person can have multiple checkout_customer_ids across different orders)
Foreign Keys:   None (customer_zip_code maps to geolocation separately to get latitude & longitude)

Notes:          - checkout_customer_id is transactional, NOT a master user account. A new 
                  one is generated for every order to freeze the shipping address.
                - ALL person-level metrics (LTV, repeat purchase, cohort retention) 
                  must group by customer_unique_id, not checkout_customer_id.
===============================================================================
*/


with source as (
    select * from {{ source('olist', 'customers') }}
),

renamed as (
    select
        customer_id as checkout_customer_id,
        customer_unique_id,
        {{ clean_string('customer_zip_code_prefix') }} as customer_zip_code,
        {{ clean_string('customer_city', 'lower') }} as customer_city,
        {{ clean_string('customer_state', 'upper') }} as customer_state
    from source
)

select * from renamed