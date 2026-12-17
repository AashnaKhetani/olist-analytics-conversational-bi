/*
===============================================================================
Model:          stg_order_payments
Source Table:   raw.olist_order_payments_dataset
Description:    Transaction details, installment counts, payment 
                methods (credit card, boleto, voucher)

Grain:          1 row per payment method used on an order
Primary Key:    order_id, payment_sequential (Composite Key)
Uniqueness:     - order_id is NOT unique (an order can use multiple payment methods)
                - payment_sequential is NOT unique across the table
Foreign Keys:   order_id (-> stg_orders)

Notes:          - A single customer checkout can be split across multiple payment 
                  types (e.g., using a voucher for $10, and a credit card for the rest)

===============================================================================
*/

with source as (
    select * from {{ source('olist', 'order_payments') }}
),

renamed as (
    select
        order_id,
        cast(payment_sequential as integer) as payment_type_sequence,
        {{ clean_string('payment_type', 'lower') }} as payment_type,
        cast(payment_installments as integer) as payment_installments,
        cast(payment_value as decimal(10, 2)) as payment_amount
    from source
)

select * from renamed