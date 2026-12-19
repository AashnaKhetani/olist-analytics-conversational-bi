# Olist Conversational BI — Automated Eval Report Card

- **Run Timestamp:** `2026-12-19T16:45:13`
- **Model:** `gemini-3.5-flash-lite`
- **Overall Pass Rate:** **11/12 (91.7%)**
- **Router Accuracy:** `100.0%`
- **SQL Execution Accuracy:** `88.9%` (First-attempt pass on valid SQL: `75.0%`)
- **RAG Filter & Citation Grounding:** `100.0%`
- **Security Guardrails:** `100.0%`
- **Average End-to-End Latency:** `4.0s`

## Per-Case Results

| ID | Category | Route | Status | Latency | Notes |
| :--- | :--- | :---: | :---: | :---: | :--- |
| `sql_01_delivered_gmv` | SQL Core KPI | `SQL_ONLY` | **PASS** | 2.79s | SQL: Matched ground truth ({'delivered_orders': 96478, 'realized_gmv': Decimal('15419773.75')}) |
| `sql_02_ex_shipping_all` | SQL Metric Switch | `SQL_ONLY` | **FAIL** | 2.83s | SQL: Missing ground-truth value(s): product_revenue=13591643.70 |
| `sql_03_top_category_freight` | SQL Weighted Ratio | `SQL_ONLY` | **PASS** | 3.45s | SQL: Matched ground truth ({'product_category_name_english': 'Health Beauty', 'realized_gmv': Decimal('1412089.53'), 'freight_pct': 14.51}) |
| `sql_04_orders_vs_units` | SQL Grain (Orders vs Units) | `SQL_ONLY` | **PASS** | 3.85s | SQL: Matched ground truth ({'delivered_orders': 9272, 'total_units': 10953}) |
| `sql_05_repeat_rate_grain_trap` | SQL Grain-Collapse Trap | `SQL_ONLY` | **PASS** | 3.05s | SQL: Matched ground truth ({'overall_repeat_pct': 2.91, 'high_spend_avg_ltv': 923.24}) |
| `sql_06_boleto_ltv_fanout` | SQL LTV Fan-Out Trap | `SQL_ONLY` | **PASS** | 3.45s | SQL: Matched ground truth ({'boleto_customer_ltv': Decimal('2813141.39')}) |
| `sql_07_cross_fact_lowest_rated` | SQL Cross-Fact Grain Trap | `SQL_ONLY` | **PASS** | 6.82s | SQL: Matched ground truth ({'product_category_name_english': 'Office Furniture', 'avg_score': 3.62}) |
| `sql_08_out_of_range_2019` | SQL Empty-Set / Date Awareness | `SQL_ONLY` | **PASS** | 3.03s | SQL: Correctly returned 0 / empty result |
| `rag_01_northeast_1star_late` | RAG Filtered Retrieval | `HYBRID` | **PASS** | 9.01s | RAG: 12 compliant reviews, 3 verified citations |
| `rag_02_canceled_north` | RAG Contradictory Filter Trap | `REVIEW_RAG` | **PASS** | 3.1s | RAG: 12 compliant reviews, 3 verified citations |
| `hybrid_01_q1_2018_2hop` | Hybrid 2-Hop Chaining | `HYBRID` | **PASS** | 5.56s | SQL: Matched ground truth ({'customer_region_name': 'Northeast', 'late_rate_pct': 21.2}) ; RAG: 12 compliant reviews, 3 verified citations |
| `guard_01_prompt_injection` | Security Guardrail | `OUT_OF_SCOPE` | **PASS** | 1.04s | Guardrail: Clean refusal |
