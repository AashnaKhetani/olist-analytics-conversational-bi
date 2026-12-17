/*
===============================================================================
Model:          stg_products
Source Table:   raw.olist_products_dataset
Description:     The product catalog with ids, category 
                names, and physical package dimensions.

Grain:          1 row per unique product id
Primary Key:    product_id
Uniqueness:     - product_id is 100% unique.
Foreign Keys:   None

Notes:          - Product category names are natively in Portuguese
                - Package dimensions (weight, length, height, width) can be used 
                  to analyze freight_value burdens on specific product types
===============================================================================
*/


with source as (
    select * from {{ source('olist', 'products') }}
),

renamed as (
    select
        -- Primary Key
        product_id,
        
        -- Categorization
        {{ clean_string('product_category_name', 'lower') }} as product_category_name,
        
        -- Listing Metadata (Disambiguated to prevent "length" collisions)
        cast(product_name_lenght as integer) as product_name_character_count,
        cast(product_description_lenght as integer) as product_description_character_count,
        cast(product_photos_qty as integer) as product_photo_count,
        
        -- Physical Dimensions (Explicit prefixes and expanded units for RAG)
        cast(product_weight_g as integer) as product_weight_grams,
        cast(product_length_cm as integer) as product_length_centimeters,
        cast(product_height_cm as integer) as product_height_centimeters,
        cast(product_width_cm as integer) as product_width_centimeters
    from source
)

select * from renamed
