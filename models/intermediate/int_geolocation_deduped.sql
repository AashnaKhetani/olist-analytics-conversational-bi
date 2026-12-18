/*
===============================================================================
Model:          int_geolocation_deduped
Source Models:  stg_geolocation
Description:    Aggregated spatial dimension calculating the geographic centroid 
                (average latitude/longitude) for every Brazilian zip code

Grain:          1 row per unique zip code prefix
Primary Key:    zip_code
Uniqueness:     - zip_code is 100% unique post-aggregation.
Foreign Keys:   None

Notes:          - Collapses the raw dataset's multiple street coordinates into 
                  a single reliable anchor point using averages
                - Enables 1-to-1 distance calculations when aliased as buyer and 
                  seller location in downstream analytical models
===============================================================================
*/


with geolocation as (
    select * from {{ ref('stg_geolocation') }}
),

deduped as (
    select
        zip_code,
        
        -- Picks the most frequently occurring city and state for this zip code
        mode(city) as city,
        mode(state_code) as state_code,
        
        -- Finds the geographic center by averaging co-ordinates belonging to a zip code
        avg(latitude) as center_latitude,
        avg(longitude) as center_longitude
    from geolocation
        where zip_code is not null
        and latitude between -34.0 and 5.5
        and longitude between -74.5 and -32.0
    group by 1
)

select * from deduped