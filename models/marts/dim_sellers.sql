{#
===============================================================================
Model:          dim_sellers
Layer:          Gold (Marts)
Grain:          1 row per unique seller_id (~3,095 rows)
Primary Key:    seller_id
Summary:        Combines cleaned merchant attributes from stg_sellers with zip-code
                centroid coordinates from int_geolocation_deduped.
                
Why this model is built this way:
1. Pure Dimension (Single Source of Truth):
   Intentionally contains NO pre-aggregated GMV, order counts, or revenue tiers.
   All seller sales metrics live exclusively on fct_order_items so Tableau date
   filters recalculate accurately and the LLM never confuses all-time totals
   with date-filtered revenue (or double-counts order-grain payments across
   multi-seller orders).
2. DRY Shared Macro + Zero-NULL Region Coverage:
   Brazil's 27-state to 5-region mapping lives in one shared dbt macro
   (macros/map_brazil_region.sql), reused by both dim_sellers and dim_customers.
   Deriving seller_region_name directly from s.seller_state—rather than pulling
   it from int_geolocation_deduped—prevents NULL regions for the small handful
   of seller zip prefixes missing from raw geolocation, while keeping
   int_geolocation_deduped focused strictly on zip-to-centroid lat/long lookup.
3. Cross-Dimension Symmetry (LLM & BI Ergonomics):
   Uses identical column order and spelled-out naming as dim_customers
   (seller_zip_code, seller_city, seller_state, seller_region_name,
   seller_latitude, seller_longitude) so Tableau maps and Text-to-SQL agents
   follow one consistent vocabulary with zero ambiguous abbreviations.
4. Defensive Spatial QA Flag:
   Exposes has_geolocation_coordinates (paralleling is_category_translated on
   dim_products and has_geolocation_coordinates on dim_customers) so Tableau
   maps and data quality monitors can audit unmapped zip codes without dropping
   merchants from the dimension or breaking fct_order_items foreign keys.
===============================================================================
#}


with sellers as (
    select * from {{ ref('stg_sellers') }}
),

-- Deduplicated zip-code centroid lookup (1 row per zip_code; safe N:1 join)
geolocation as (
    select * from {{ ref('int_geolocation_deduped') }}
),

final as (
    select
        -- Primary key
        s.seller_id,

        -- Seller geographic attributes (symmetric order & naming with dim_customers)
        s.seller_zip_code,
        s.seller_city,
        s.seller_state,

        -- Macro-driven executive region (DRY single source of truth; 0% NULLs)
        -- Derived from seller_state directly instead of geolocation join
        {{ map_brazil_region('s.seller_state') }} as seller_region_name,

        -- Zip-code centroid coordinates for Tableau maps (NULL if zip absent in geolocation)
        geo.center_latitude as seller_latitude,
        geo.center_longitude as seller_longitude,

        -- Spatial coverage audit flag (preserves all sellers while flagging missing coords)
        (
            geo.center_latitude is not null
            and geo.center_longitude is not null
        ) as has_geolocation_coordinates
    from sellers as s
    left join geolocation as geo
        on s.seller_zip_code = geo.zip_code
)

select * from final