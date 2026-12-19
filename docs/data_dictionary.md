# Gold Layer Data Dictionary

Authoritative business reference for the five Gold mart tables materialized in DuckDB (`olist_ecommerce_data.duckdb`) and exported to `exports/csv/` (Tableau Public) and `exports/parquet/` (standalone analytics / ML).

---

## 1. Summary of Gold Mart Tables

| Table | Type | Grain (Primary Key) | Approx. Rows | Primary Analytical Use Cases |
| :--- | :--- | :--- | :---: | :--- |
| **`fct_orders`** | Fact | 1 row per `order_id` | ~99,441 | Order volume, realized vs. gross GMV, delivery SLAs, payment splits/installments, customer reviews |
| **`fct_order_items`** | Fact | 1 row per line item (`order_item_key` on `order_id` + `order_item_id`) | ~112,650 | Product/category & seller GMV, ex-shipping product revenue, units sold, shipping fees, Haversine distance, seller dispatch SLA |
| **`dim_customers`** | Dimension | 1 row per unique person (`customer_unique_id`) | ~96,096 | Customer geography, acquisition cohorts, repeat-buyer flags, realized LTV, spend tiers |
| **`dim_products`** | Pure Dimension | 1 row per `product_id` | ~32,951 | Translated English/Portuguese categories, executive macro-categories, weight tiers, package dimensions |
| **`dim_sellers`** | Pure Dimension | 1 row per `seller_id` | ~3,095 | Merchant geographic distribution, macro-region coverage, spatial map coordinates |

**Dataset Coverage:** Historical order data spans **`2016-09-04` to `2018-10-17`** (`America/Sao_Paulo` local dates). Complete operational reporting covers the 20 full months from **`2017-01-01` to `2018-08-31`** (Sep–Dec 2016 beta ramp and Sep–Oct 2018 tail are sparse).

---

## 2. BI & LLM Query Routing Rules (Guardrails)

* **Multi-Fact Separation:** Query `fct_orders` for order counts, payment splits/installments, delivery SLAs, and reviews; query `fct_order_items` for product, category, or seller GMV/revenue, units sold, shipping distance, and seller dispatch SLA. Never flat-join `fct_orders` directly to `fct_order_items` in SQL (prevents order-level duplication on multi-item orders). In Tableau, connect them via **Logical Relationships ("Noodles")** on `order_id`.
* **GMV vs. Product Revenue (Standardized Across SQL, Tableau & LLM):**
  * **GMV (Gross Merchandise Value, includes shipping):** Use `SUM(order_total_charge)` on `fct_orders` or `SUM(total_item_charge)` on `fct_order_items`. Both equal `item_price + item_shipping_fee` and reconcile to the cent (`R$15,843,553.24` gross / `R$15,419,773.75` delivered across full history).
  * **Product Revenue (ex-shipping):** Use `SUM(item_price)` on `fct_order_items` when isolating catalog merchandise sales without freight.
* **Realized vs. Gross Demand:** Filter `is_delivered_order = true` (`order_status = 'delivered'`) for realized sales GMV and revenue. Include all statuses only for gross ordered demand, cancellation rates, customer review sentiment, or checkout behavior analysis.
* **Historical Date Anchoring:** Never use `CURRENT_DATE` or `NOW()` in BI or LLM SQL queries. Anchor relative time expressions (e.g., "last 3 months", "latest year") to `MAX(order_purchased_date_brazil_time)` (`2018-10-17`, or `2018-08-31` for complete operational months).
* **No Fan-Out on Customer LTV:** When joining `fct_orders` or `fct_order_items` to `dim_customers` on `customer_unique_id`, use `dim_customers` columns for **filtering and `GROUP BY` slicing only**—never `SUM()` `dim_customers.lifetime_*` columns across a fact join.
* **Pure Catalog & Merchant Dimensions:** `dim_products` and `dim_sellers` intentionally hold **no pre-aggregated sales or revenue totals**. All product and seller revenue metrics calculate dynamically from `fct_order_items` so date filters stay accurate.
* **Counting Orders vs. Units on `fct_order_items`:** Use `COUNT(order_item_key)` for units/line items sold and `COUNT(DISTINCT order_id)` for order counts—never `COUNT(*)` for orders.
* **Dynamic Weighted Ratios:** Shipping-to-price ratio is intentionally omitted as a row-level column to prevent unweighted "average of ratios" errors. Always compute it dynamically as `SUM(item_shipping_fee) / NULLIF(SUM(item_price), 0)`.
* **Timezones:** All raw timestamps are stored in UTC (`*_at_utc`). Daily/monthly BI reporting and delivery SLA day counts convert UTC timestamps to **`America/Sao_Paulo`** local dates (`order_purchased_date_brazil_time`) before comparing against `order_estimated_delivery_date_brazil_time`.

---

## 3. Key Derived Metrics & Business Definitions

### `fct_orders`
* **Keys & Guardrails:**
  * `order_id`: Primary key (1 row per order).
  * `customer_unique_id`: Foreign key (`N:1`) to `dim_customers`, resolved from raw `checkout_customer_id`.
  * `is_delivered_order`: Boolean guardrail (`order_status = 'delivered'`).
* **Timezone-Aligned Delivery SLAs (all dates converted to `America/Sao_Paulo`):**
  * `order_purchased_date_brazil_time`: Local Brazil `DATE` of purchase; preferred axis for BI trend charts.
  * `actual_delivery_days`: Calendar days between local purchase date and local delivery date (`NULL` unless `order_status = 'delivered'` and delivery timestamp is present, even if a stray raw delivery timestamp exists on a canceled/non-delivered order).
  * `estimated_delivery_days`: Promised transit window in calendar days between local purchase date and `order_estimated_delivery_date_brazil_time`.
  * `delivery_delay_days`: `date_diff('day', order_estimated_delivery_date_brazil_time, local_delivery_date)` — positive values indicate late deliveries; `0` = on time; negative = early (`NULL` unless `order_status = 'delivered'` with a valid delivery timestamp).
  * `is_delivered_late`: Boolean (`true` when local Brazil delivery date > `order_estimated_delivery_date_brazil_time`; `NULL` unless `order_status = 'delivered'` with a valid delivery timestamp). Raw UTC delivery timestamps remain preserved separately for auditability.
* **Cart Totals & Financial Reconciliation (BRL):**
  * `order_total_charge`: **Order-level GMV** (`total_item_price + total_item_shipping_fee` across all items in the order; `0` for itemless canceled/unavailable orders). Reconciles 1:1 with `SUM(fct_order_items.total_item_charge)`.
  * `order_total_payment_amount` / `credit_card_payment_amount`: Settled payment totals rolled up from `int_order_payments_aggregated`.
  * `payment_vs_order_charge_diff`: `round(order_total_payment_amount - order_total_charge, 2)` — reconciliation variance flagging itemless canceled orders, vouchers, or rounding differences.
  * `max_installment_count`, `requires_capital_float` (`> 1` installment), `installment_bracket`, & `installment_bracket_sort_order`: Credit-card installment (*parcelas*) behavior and working-capital float signals.
  * `is_split_payment`, `primary_payment_type`, & `payment_types_used`: Payment method mix (`credit_card`, `boleto`, `voucher`, `debit_card`, or `unknown`).
* **Deduplicated Customer Reviews:**
  * `has_review`, `latest_review_score` (`1`–`5`), `review_comment_title`, `review_comment_message`, `review_answered_at_utc`, `has_multiple_reviews`, & `review_score_trend`: Latest survey per order after deduplicating multi-review orders.
  * *Text & Coverage Notes:* Reviews are retained across **all order statuses** (including canceled/undelivered orders, which capture detractor sentiment). `review_comment_title` and `review_comment_message` are written in **Portuguese** and are `NULL` when customers submit a star rating without written text.

### `fct_order_items`
* **Keys & Pushed-Down Context:**
  * `order_item_key`: Single-column MD5 surrogate primary key on `order_id || '-' || order_item_id`.
  * Foreign keys (`N:1`): `order_id` (`fct_orders`), `product_id` (`dim_products`), `seller_id` (`dim_sellers`), and `customer_unique_id` (`dim_customers`).
  * `is_delivered_order`, `order_purchased_date_brazil_time`, & `is_order_delivered_late`: Pushed down from order header so BI can slice realized GMV and late-delivery rates by category, weight tier, or seller (`is_order_delivered_late` is `NULL` unless `order_status = 'delivered'` with a valid delivery timestamp).
* **Additive Line-Item Financials (BRL):**
  * `total_item_charge`: `item_price + item_shipping_fee` — **authoritative measure for line-item, category, and seller GMV** (matches Tableau dashboards and reconciles 1:1 with `fct_orders.order_total_charge`).
  * `item_price`: Catalog / product revenue excluding shipping.
  * `item_shipping_fee`: Shipping fee allocated to the line item.
* **Point-in-Time Logistics:**
  * `is_seller_customer_same_state`: Boolean (`seller_state = customer_state` at checkout).
  * `is_seller_customer_same_region`: Boolean comparing seller and customer Brazilian macro-regions at checkout.
  * `seller_to_customer_distance_km`: Great-circle Haversine distance (km) between seller and customer zip-code centroids (`NULL` if either zip prefix is missing from geolocation or falls outside Brazil's valid coordinate bounds).
* **Seller Dispatch SLA (Carrier Handoff):**
  * `seller_ship_to_carrier_deadline_at_utc` vs. `order_shipped_to_carrier_at_utc`: Contracted merchant dispatch deadline vs. actual carrier handoff (UTC).
  * `is_seller_shipped_on_time`: Boolean (`order_shipped_to_carrier_at_utc <= seller_ship_to_carrier_deadline_at_utc`; `NULL` if unshipped).
  * `seller_dispatch_delay_days`: `round(date_diff('hour', seller_ship_to_carrier_deadline_at_utc, order_shipped_to_carrier_at_utc) / 24.0, 2)` — positive = missed deadline (late); negative = shipped early (`NULL` if unshipped).

### `dim_customers`
* **Identity & Integrity:**
  * Unifies repeat checkouts to 1 row per `customer_unique_id` (raw `checkout_customer_id` is not exposed). Retains all placed customers—including canceled-only buyers—to preserve 100% referential integrity with fact tables.
* **Geography:**
  * `customer_zip_code`, `customer_city`, `customer_state`, `customer_region_name`, `customer_latitude`, `customer_longitude`, & `has_geolocation_coordinates`: Reflects the address from the customer's most recent placed order.
* **Realized LTV & Repeat Metrics (Delivered Orders Only, BRL):**
  * `lifetime_delivered_order_count`, `lifetime_item_count`, `lifetime_item_spend`, `lifetime_shipping_spend`, `lifetime_total_spend`, & `average_order_spend` (`lifetime_total_spend / NULLIF(lifetime_delivered_order_count, 0)`).
  * `is_repeat_customer`: `true` when `lifetime_delivered_order_count > 1`.
  * `customer_spend_tier` & `customer_spend_tier_sort_order`: `1` = `No Delivered Spend` (0 delivered orders), `2` = `Low Spend (<150 BRL)`, `3` = `Mid Spend (150-499 BRL)`, `4` = `High Spend (500+ BRL)`.
* **Lifecycle & Experience Metrics (All Placed Orders):**
  * `lifetime_order_count`, `acquisition_cohort_month` (month of `first_order_at_utc`), `first_order_at_utc`, `latest_order_at_utc`, `first_to_last_order_days`, `has_used_installments` (ever used `> 1` installment), & `average_review_score` (`1.00`–`5.00`, capturing detractors even on non-delivered orders).

### `dim_products`
* **Category Translation & Executive Rollups:**
  * `product_category_name_portuguese`: Lowercased raw category (`'uncategorized'` when NULL) preserved for ops debugging.
  * `product_category_name_english`: Title Case English label mapped from `product_category_name_translation.csv`. Displays `'Uncategorized'` when raw category is NULL, and `'Untranslated'` when a Portuguese label is missing from the translation seed.
  * `is_category_translated`: Boolean audit flag (`true` when matched in the translation seed).
  * `product_macro_category`: Consolidates 70+ granular categories into 11 executive departments (`Home & Living`, `Electronics & Tech`, `Health & Beauty`, `Fashion & Accessories`, `Sports, Books & Leisure`, `Auto, Tools
