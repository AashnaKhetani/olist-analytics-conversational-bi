/*
===============================================================================
Model:          stg_geolocation
Source Table:   raw.olist_geolocation_dataset
Description:    Raw geographic coordinates for 
                Brazilian zip codes

Grain:          1 row per recorded coordinate point
Primary Key:    None (no true unique identifier exists natively)
Uniqueness:     - zip_code (raw geolocation_zip_code_prefix) is NOT unique.
                - The table contains multiple different lat/long points for the 
                  same zip code prefix
Foreign Keys:   None 

===============================================================================
*/

with source as (
    select * from {{ source('olist', 'geolocation') }}
),

renamed as (
    select
        {{ clean_string('geolocation_zip_code_prefix') }} as zip_code,
        cast(geolocation_lat as double) as latitude,
        cast(geolocation_lng as double) as longitude,
        {{ clean_string('geolocation_city', 'lower') }} as city,
        {{ clean_string('geolocation_state', 'upper') }} as state_code
    from source
)

select * from renamed