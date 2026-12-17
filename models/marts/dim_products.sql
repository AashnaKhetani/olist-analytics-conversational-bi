{#
===============================================================================
Model:          dim_products
Layer:          Gold (Marts)
Grain:          1 row per unique product_id (~32,951 rows)
Primary Key:    product_id
Summary: Standardizes product catalog attributes, maps Portuguese categories
             to English via the translation seed, and computes package volume (cm3).
             When a new untranslated category appears, anyone on analytics ops adds 
             one row to the CSV and runs dbt seed—zero SQL edits
             intentionally left sales metrics off dim_products and dim_sellers
             to prevent RAG hallucinations and Tableau fan-out 

Why this model is built this way:
1. Pure Dimension (Single Source of Truth):
   Intentionally contains NO pre-aggregated sales or revenue columns.
   All product sales metrics live exclusively on fct_order_items so Tableau
   date filters always recalculate accurately and the LLM never confuses
   all-time totals with date-filtered revenue.
2. Scalable Translation Handling (Data vs. Code):
   Never hardcode missing translations inside SQL CASE statements. Missing
   seed entries map to 'Untranslated' + a boolean flag (is_category_translated),
   while a severity:warn test on stg_products alerts ops to add new rows to
   the seed CSV—zero SQL edits required as new categories launch.
3. Key-First, Format-Last Pattern:
   Executive groupings (product_macro_category) run against the raw snake_case
   key first. Title Case display formatting for Tableau happens only in the
   final SELECT so UI changes never break downstream logic.
4. Defensive Data Handling:
   Separates 'uncategorized' (NULL in raw data) from 'untranslated' (missing
   from seed), and flags 0-gram weight anomalies as 'Unknown' in the weight
   tier while preserving the raw weight column for auditing.
===============================================================================
#}

with products as (
    select * from {{ ref('stg_products') }}
),

-- Normalize the translation seed once up front for a reliable LEFT JOIN
translations as (
    select
        lower(trim(product_category_name)) as product_category_name_portuguese,
        lower(trim(product_category_name_english)) as product_category_name_english
    from {{ ref('product_category_name_translation') }}
),

-- Step 1: Join catalog attributes to English translations (N:1, grain-safe)
product_base as (
    select
        p.product_id,

        -- Preserve original Portuguese label so ops/analysts can debug untranslated items
        coalesce(p.product_category_name, 'uncategorized') as product_category_name_portuguese,

        -- Raw snake_case key used for CASE logic BEFORE display formatting
        -- Separates truly missing source categories from missing seed translations
        case
            when p.product_category_name is null then 'uncategorized'
            when t.product_category_name_english is not null then t.product_category_name_english
            else 'untranslated'
        end as category_key_english,

        -- Audit flag for tracking translation coverage in BI / data quality monitors
        t.product_category_name_english is not null as is_category_translated,

        -- Listing metadata (spelled-out names from stg_products)
        p.product_name_character_count,
        p.product_description_character_count,
        p.product_photo_count,

        -- Physical package dimensions (expanded units prevent LLM unit hallucinations)
        p.product_weight_grams,
        p.product_length_centimeters,
        p.product_height_centimeters,
        p.product_width_centimeters,
        (
            p.product_length_centimeters
            * p.product_height_centimeters
            * p.product_width_centimeters
        ) as product_volume_cubic_centimeters
    from products as p
    left join translations as t
        on p.product_category_name = t.product_category_name_portuguese
),

-- Step 2: Build executive tiers from clean keys and apply Tableau formatting last
final as (
    select
        -- Primary key
        product_id,

        -- Category labels & translation coverage flag
        product_category_name_portuguese,
        -- DuckDB has no built-in INITCAP(), so split words and capitalize each cleanly
        array_to_string(
            [
                upper(substr(word, 1, 1)) || substr(word, 2)
                for word in string_split(replace(category_key_english, '_', ' '), ' ')
            ],
            ' '
        ) as product_category_name_english,
        is_category_translated,

        -- Executive macro-category (rolls 70+ granular categories into clean BI departments)
        -- Includes known Olist seed typos (e.g., home_confort, fashio_female_clothing)
        case
            when category_key_english = 'uncategorized' then 'Uncategorized'
            when category_key_english = 'untranslated' then 'Untranslated'
            when category_key_english in (
                'bed_bath_table', 'furniture_decor', 'housewares', 'garden_tools',
                'furniture_living_room', 'office_furniture', 'kitchen_dining_laundry_garden_furniture',
                'furniture_bedroom', 'furniture_mattress_and_upholstery', 'home_appliances',
                'home_appliances_2', 'small_appliances', 'small_appliances_home_oven_and_coffee',
                'portable_kitchen_appliances', 'home_confort', 'home_comfort', 'home_comfort_2',
                'air_conditioning', 'home_construction', 'costruction_tools_garden',
                'construction_tools_garden', 'la_cuisine', 'flowers'
            ) then 'Home & Living'
            when category_key_english in (
                'computers_accessories', 'telephony', 'electronics', 'consoles_games',
                'computers', 'audio', 'tablets_printing_image', 'fixed_telephony',
                'cine_photo', 'dvds_blu_ray', 'cds_dvds_musicals', 'music',
                'musical_instruments', 'signaling_and_security', 'gaming_pc'
            ) then 'Electronics & Tech'
            when category_key_english in (
                'health_beauty', 'perfumery', 'diapers_and_hygiene'
            ) then 'Health & Beauty'
            when category_key_english in (
                'watches_gifts', 'fashion_bags_accessories', 'luggage_accessories',
                'fashion_shoes', 'fashion_male_clothing', 'fashion_underwear_beach',
                'fashio_female_clothing', 'fashion_female_clothing', 'fashion_sport',
                'fashion_childrens_clothes'
            ) then 'Fashion & Accessories'
            when category_key_english in (
                'sports_leisure', 'party_supplies', 'christmas_supplies',
                'arts_and_craftmanship', 'art', 'books_general_interest',
                'books_technical', 'books_imported', 'stationery'
            ) then 'Sports, Books & Leisure'
            when category_key_english in (
                'auto', 'construction_tools_construction', 'costruction_tools_tools',
                'construction_tools_tools', 'construction_tools_lights',
                'construction_tools_safety', 'industry_commerce_and_business',
                'agro_industry_and_commerce'
            ) then 'Auto, Tools & Industry'
            when category_key_english in (
                'toys', 'baby', 'pet_shop', 'cool_stuff'
            ) then 'Baby, Toys & Pets'
            when category_key_english in (
                'food', 'drinks', 'food_drink'
            ) then 'Food & Drink'
            else 'Other'
        end as product_macro_category,

        -- Parcel weight tiers for freight cost & delivery SLA analysis
        -- Defensive check: treats NULL and 0-gram raw anomalies as 'Unknown'
        case
            when product_weight_grams is null or product_weight_grams <= 0 then 'Unknown'
            when product_weight_grams < 500 then 'Lightweight (<500g)'
            when product_weight_grams < 2000 then 'Standard (500g-2kg)'
            when product_weight_grams < 10000 then 'Heavy (2-10kg)'
            else 'Bulky (10kg+)'
        end as product_weight_tier,
        -- Numeric sort helper so Tableau sorts Lightweight -> Bulky instead of A-Z
        case
            when product_weight_grams is null or product_weight_grams <= 0 then 99
            when product_weight_grams < 500 then 1
            when product_weight_grams < 2000 then 2
            when product_weight_grams < 10000 then 3
            else 4
        end as product_weight_tier_sort_order,

        -- Listing metadata & physical package dimensions
        product_name_character_count,
        product_description_character_count,
        product_photo_count,
        product_weight_grams,
        product_length_centimeters,
        product_height_centimeters,
        product_width_centimeters,
        product_volume_cubic_centimeters
    from product_base
)

select * from final
