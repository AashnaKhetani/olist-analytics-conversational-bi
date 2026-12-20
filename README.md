# Olist Conversational BI: Governed Text-to-SQL & Cross-Lingual RAG over a dbt Medallion Warehouse

![Gemini LLM](https://img.shields.io/badge/Gemini_LLM-Text--to--SQL_%26_Synthesis-4285F4?style=flat-square&logo=google&logoColor=white)
![Hugging Face](https://img.shields.io/badge/Hugging_Face-multilingual--e5--small-FFD21E?style=flat-square&logo=huggingface&logoColor=black)
![dbt Core](https://img.shields.io/badge/dbt_Core-Medallion_Architecture-FF694B?style=flat-square&logo=dbt&logoColor=white)
![DuckDB](https://img.shields.io/badge/DuckDB-OLAP_Engine-FFF000?style=flat-square&logo=duckdb&logoColor=black)
![Streamlit](https://img.shields.io/badge/Streamlit-Interactive_BI-FF4B4B?style=flat-square&logo=streamlit&logoColor=white)
![Evals](https://img.shields.io/badge/Automated_Evals-12%2F12_(100%25)-10B981?style=flat-square)

An end-to-end **LLM-powered Conversational BI and Analytics Engineering platform** built on the Brazilian E-Commerce Public Dataset by Olist. Combining a tested **dbt Core + DuckDB Kimball Star Schema** with an agentic **Gemini LLM + Cross-Lingual RAG** engine, the system lets stakeholders query structured business metrics and unstructured Portuguese customer reviews in plain English—delivering AST-guarded SQL results, auto-generated charts, and cited executive insights validated by an automated **12/12** evaluation suite.

---

## Executive Snapshot

| Dimension | Delivered Capability & Verified Scale |
| :--- | :--- |
| **Data Foundation** | **99,441** orders (`96,478` delivered), **112,650** line items, **96,096** unique shoppers, and **1,000,163** raw GPS pings modeled across Bronze, Silver, and Gold layers |
| **Financial Governance** | Standardized GMV (`price + shipping`) reconciled across BI and AI: **R$ 15.84M** gross / **R$ 15.42M** realized, enforced via a centralized semantic layer (`semantic_layer.yaml`) |
| **Cross-Lingual RAG** | **38,935** substantive Portuguese reviews embedded locally on Apple Silicon (`MPS`) via Hugging Face `intfloat/multilingual-e5-small` (`384`-dim, `57 MB` exact NumPy index) |
| **Safety & Guardrails** | Compiler-level **`sqlglot` AST validation**, read-only DuckDB isolation, 3-attempt SQL self-correction loop, and prompt-injection blocking |
| **Evaluation Rigor** | Automated 12-case golden regression suite measuring Execution Accuracy, RAG metadata compliance, and citation grounding: **`75.0%` → `91.7%` → `100.0%`** (`3.7s` avg latency) |
| **Infrastructure Cost** | **$0 / month** operating footprint (DuckDB + local Hugging Face embeddings + rate-limit-resilient Gemini Free Tier) |

---

## 1. End-to-End System Architecture

Unlike standalone LLM chatbots that query raw CSVs or rely solely on vector search, this platform separates **deterministic computation** (dbt + DuckDB) from **semantic reasoning** (LLM + Cross-Lingual RAG), bridged by a shared governance layer:

```mermaid
flowchart TB
    classDef source fill:#f1f5f9,stroke:#64748b,stroke-width:1.5px,color:#0f172a
    classDef data fill:#fef3c7,stroke:#d97706,stroke-width:1.5px,color:#451a03
    classDef gov fill:#e0e7ff,stroke:#4f46e5,stroke-width:1.5px,color:#1e1b4b
    classDef ai fill:#f3e8ff,stroke:#7c3aed,stroke-width:1.5px,color:#2e1065
    classDef rag fill:#ccfbf1,stroke:#0d9488,stroke-width:1.5px,color:#134e4a
    classDef ui fill:#d1fae5,stroke:#059669,stroke-width:1.5px,color:#064e3b

    subgraph L1["1. Data Engineering Layer (dbt Core + DuckDB)"]
        direction LR
        RAW[("Raw Olist CSVs<br/>& Category Seeds")]:::source
        MED["Medallion Pipeline<br/>Bronze → Silver → Gold"]:::data
        GOLD[("Gold Star Schema<br/>5 Physical Mart Tables")]:::data
        RAW --> MED --> GOLD
    end

    subgraph L2["2. Governance & Indexing Layer"]
        direction LR
        SEM["Semantic Rulebook<br/>& Schema Snapshot<br/>(YAML + JSON)"]:::gov
        EMB["Cross-Lingual Index<br/>38,935 PT Reviews<br/>(HF multilingual-e5-small)"]:::rag
    end

    subgraph L3["3. Agentic Conversational BI Engine"]
        direction LR
        RTR["Intent Router<br/>& Filter Extractor<br/>(Gemini)"]:::ai
        SQL["Guarded Text-to-SQL<br/>sqlglot AST + Reflection Loop"]:::ai
        RET["Metadata Pre-Filtered RAG<br/>+ 2-Hop Region Chaining"]:::rag
        SYN["Grounded Executive<br/>Synthesizer"]:::ai
        RTR --> SQL
        RTR --> RET
        SQL -.->|"2-Hop Winner(s)"| RET
        SQL --> SYN
        RET --> SYN
    end

    subgraph L4["4. Delivery, Audit & Quality Assurance"]
        direction LR
        APP["Streamlit Analytics UI<br/>Charts · SQL · PT Receipts"]:::ui
        EVAL["Automated Eval Suite<br/>12 Golden Regression Cases<br/>(100% Pass Rate)"]:::ui
    end

    GOLD --> SEM
    GOLD --> EMB
    GOLD -.->|"Read-Only Query"| SQL
    SEM --> SQL
    EMB --> RET
    SYN --> APP
    EVAL -.->|"Execution & Citation Audits"| L3

    style L1 fill:#fffbeb,stroke:#f59e0b,stroke-width:1.5px,color:#78350f
    style L2 fill:#eef2ff,stroke:#6366f1,stroke-width:1.5px,color:#312e81
    style L3 fill:#faf5ff,stroke:#9333ea,stroke-width:1.5px,color:#581c87
    style L4 fill:#ecfdf5,stroke:#10b981,stroke-width:1.5px,color:#065f46
```

---

## 2. Data Engineering: Medallion Architecture & Lineage

The dbt pipeline enforces strict grain separation and unidirectional lineage across three transformation layers, preventing fan-out bugs before data ever reaches BI tools or AI agents:

```mermaid
flowchart LR
    classDef src fill:#f1f5f9,stroke:#64748b,stroke-width:1.5px,color:#0f172a
    classDef brz fill:#ffedd5,stroke:#ea580c,stroke-width:1.5px,color:#431407
    classDef slv fill:#e0f2fe,stroke:#0284c7,stroke-width:1.5px,color:#0c4a6e
    classDef gld fill:#fef3c7,stroke:#ca8a04,stroke-width:1.5px,color:#422006

    subgraph Sources["Raw Sources & Seeds"]
        RAW[("8 Raw Olist CSVs<br/>(~100k Orders)")]:::src
        SEED[("PT → EN Category<br/>Translation Seed")]:::src
    end

    subgraph Bronze["Bronze Layer: Staging (Views)"]
        STG_ORD["stg_orders<br/>99,441 rows"]:::brz
        STG_ITM["stg_order_items<br/>112,650 rows"]:::brz
        STG_PAY["stg_order_payments<br/>103,886 rows"]:::brz
        STG_REV["stg_order_reviews<br/>99,224 rows (PT preserved)"]:::brz
        STG_GEO["stg_geolocation<br/>1,000,163 GPS pings"]:::brz
        STG_ENT["stg_customers (99,441)<br/>stg_products (32,951)<br/>stg_sellers (3,095)"]:::brz
    end

    subgraph Silver["Silver Layer: Intermediate (Grain & Enrichment)"]
        INT_GEO["int_geolocation_deduped<br/>View · 19,015 zips"]:::slv
        INT_ITM_AGG["int_order_items_aggregated<br/>View · 98,666 orders"]:::slv
        INT_PAY_AGG["int_order_payments_aggregated<br/>View · 99,440 orders"]:::slv
        INT_REV_DED["int_order_reviews_deduped<br/>View · 98,673 orders"]:::slv
        INT_CUST["int_customer_metrics<br/>Table · 96,096 shoppers"]:::slv
        INT_ITM_ENR["int_order_items_enriched<br/>Table · 112,650 items + Haversine km"]:::slv
    end

    subgraph Gold["Gold Layer: Kimball Star Schema (Physical Tables)"]
        DIM_CUST["dim_customers<br/>Customer Grain + LTV Tiers"]:::gld
        DIM_PROD["dim_products<br/>32,951 SKUs (EN Categories)"]:::gld
        DIM_SELL["dim_sellers<br/>3,095 Sellers + Geo"]:::gld
        FCT_ORD["fct_orders<br/>99,441 rows · Order Grain"]:::gld
        FCT_ITM["fct_order_items<br/>112,650 rows · Item Grain"]:::gld
    end

    RAW --> STG_ORD & STG_ITM & STG_PAY & STG_REV & STG_GEO & STG_ENT

    STG_GEO --> INT_GEO
    STG_ITM --> INT_ITM_AGG & INT_ITM_ENR
    STG_PAY --> INT_PAY_AGG
    STG_REV --> INT_REV_DED
    STG_ORD --> INT_CUST & INT_ITM_ENR & FCT_ORD
    STG_ENT --> INT_CUST & INT_ITM_ENR & DIM_CUST & DIM_PROD & DIM_SELL
    SEED --> DIM_PROD

    INT_GEO --> INT_ITM_ENR & DIM_CUST & DIM_SELL
    INT_CUST --> DIM_CUST
    INT_ITM_AGG --> FCT_ORD
    INT_PAY_AGG --> FCT_ORD
    INT_REV_DED --> FCT_ORD
    INT_ITM_ENR --> FCT_ITM

    style Sources fill:#f8fafc,stroke:#94a3b8,stroke-width:1.5px,color:#334155
    style Bronze fill:#fff7ed,stroke:#fb923c,stroke-width:1.5px,color:#9a3412
    style Silver fill:#f0f9ff,stroke:#38bdf8,stroke-width:1.5px,color:#075985
    style Gold fill:#fefce8,stroke:#eab308,stroke-width:1.5px,color:#854d0e
```

---

## 3. Gold Layer: Kimball Star Schema

Order-header events (`fct_orders`) and line-item events (`fct_order_items`) are isolated into separate fact tables sharing conformed dimensions—eliminating multi-grain revenue fan-out across both traditional BI and Text-to-SQL queries:

```mermaid
erDiagram
    dim_customers ||--o{ fct_orders : "places"
    dim_customers ||--o{ fct_order_items : "purchases"
    dim_products ||--o{ fct_order_items : "included in"
    dim_sellers ||--o{ fct_order_items : "fulfills"
    fct_orders ||--|{ fct_order_items : "contains"

    dim_customers {
        string customer_unique_id PK
        string customer_region_name
        string customer_state
        string customer_city
        int total_orders
        boolean is_repeat_customer
        decimal lifetime_total_spend
        string customer_spend_tier
    }

    dim_products {
        string product_id PK
        string product_category_name_english
        string product_macro_category
        int product_weight_g
        int product_volume_cm3
    }

    dim_sellers {
        string seller_id PK
        string seller_zip_code_prefix
        string seller_city
        string seller_state
        double seller_lat
        double seller_lng
    }

    fct_orders {
        string order_id PK
        string customer_unique_id FK
        string order_status
        boolean is_delivered_order
        date order_purchased_date_brazil_time
        int actual_delivery_days
        int estimated_delivery_days
        int delivery_delay_days
        boolean is_delivered_late
        decimal order_total_charge
        string primary_payment_type
        boolean has_review
        int latest_review_score
    }

    fct_order_items {
        string order_item_key PK
        string order_id FK
        string product_id FK
        string seller_id FK
        boolean is_delivered_order
        decimal item_price
        decimal item_shipping_fee
        decimal total_item_charge
        int seller_dispatch_delay_days
        double seller_to_customer_distance_km
    }
```

---

## 4. Conversational BI: Agentic Routing, Guardrails & 2-Hop RAG Flow

Every natural-language prompt moves through an explicit multi-stage orchestration pipeline with deterministic validation before execution and grounding checks on qualitative outputs:

```mermaid
flowchart TD
    classDef input fill:#f1f5f9,stroke:#64748b,stroke-width:1.5px,color:#0f172a
    classDef router fill:#ede9fe,stroke:#7c3aed,stroke-width:1.5px,color:#2e1065
    classDef sql fill:#dbeafe,stroke:#2563eb,stroke-width:1.5px,color:#1e3a8a
    classDef guard fill:#ffe4e6,stroke:#e11d48,stroke-width:1.5px,color:#881337
    classDef rag fill:#ccfbf1,stroke:#0d9488,stroke-width:1.5px,color:#134e4a
    classDef out fill:#d1fae5,stroke:#059669,stroke-width:1.5px,color:#064e3b

    Q(["User Question (English)"]):::input --> RTR["Intent Router (JSON Mode · temp=0.0)<br/>Extracts Route + Metadata Filters + rag_top_n"]:::router

    RTR -->|"OUT_OF_SCOPE<br/>(Prompt Injection / Off-Topic)"| REF["Clean Refusal<br/>(Zero DB Execution)"]:::guard

    RTR -->|"SQL_ONLY / HYBRID"| GEN["SQL Generator<br/>Injects Schema Snapshot + Semantic Layer"]:::sql
    GEN --> AST{"sqlglot AST Guard<br/>Read-Only? Gold-Only?<br/>No Fan-Out? No CURRENT_DATE?"}:::guard
    AST -->|"Rejected (up to 3x)"| GEN
    AST -->|"Approved"| DDB[("Read-Only DuckDB<br/>Execution")]:::sql
    DDB -->|"Runtime Error"| GEN

    DDB -->|"HYBRID: 2-Hop Chain<br/>Slice Top-N Winning Region(s)"| PRE
    RTR -->|"REVIEW_RAG"| PRE["Metadata Pre-Filter<br/>Region · Date Range · Stars · Late / Non-Delivered"]:::rag

    PRE --> VEC["Cross-Lingual Dense Search<br/>intfloat/multilingual-e5-small<br/>Exact Cosine Similarity (NumPy)"]:::rag
    VEC --> TOPK["Top-K Grounded Portuguese Reviews<br/>+ Verified order_ids"]:::rag

    DDB -->|"Exact Table"| SYN["Executive Synthesizer<br/>Answers Strictly from Tool Output + Citations"]:::out
    TOPK --> SYN
    SYN --> UI(["Streamlit UI: Answer · Auto-Chart · Expandable SQL & PT Reviews"]):::out
```

---

## 5. Evaluation-Driven Development (Automated Regression Suite)

Rather than relying on manual "vibe-checking," an automated evaluation harness (`conversational_bi/evals/`) benchmarks the end-to-end system against a **12-case golden suite** covering core KPIs, order-vs-unit grain traps, cohort LTV fan-out, cross-fact joins, out-of-range dates, contradictory RAG filters (`canceled` vs. `late`), 2-hop region chaining, and adversarial prompt injection.

Every run grades **Router Accuracy**, **SQL Execution Accuracy** (comparing outputs against verified ground-truth DuckDB queries), **RAG Metadata Compliance & Citation Anti-Hallucination** (regex-verifying 100% of cited 32-char `order_id`s exist in retrieved context), and **Security Guardrails**:

| Iteration | Overall Pass | Router | SQL Execution Accuracy | RAG Grounding & Filters | Security Guardrails | Engineering Root Cause & Fix |
| :--- | :---: | :---: | :---: | :---: | :---: | :--- |
| **v1 Baseline** ([report](conversational_bi/evals/eval_report_v1_baseline.md)) | `9/12 (75.0%)` | `100.0%` | `66.7%` | `100.0%` | `100.0%` | Initial full build; exposed 3 silent SQL business-logic bugs that executed with zero syntax errors (`sql_02`, `sql_05`, `sql_06`). |
| **v2** ([report](conversational_bi/evals/eval_report_v2.md)) | `11/12 (91.7%)` | `100.0%` | `88.9%` | `100.0%` | `100.0%` | Eliminated router paraphrasing on `SQL_ONLY` routes and codified mixed-grain CTE + cohort LTV rules in `semantic_layer.yaml` (`sql_05`, `sql_06` fixed). |
| **v3 (Pre-`rag_top_n`)** | `11/12 (91.7%)` | `100.0%` | `100.0%` | `66.7%` | `100.0%` | Resolved conflicting `is_delivered_order = true` default on ex-shipping revenue (`sql_02` fixed); surfaced 2-hop over-broadening when SQL returns a 5-region leaderboard without `LIMIT 1`. |
| **v3 Final** ([report](conversational_bi/evals/eval_report.md)) | **`12/12 (100.0%)`** | **`100.0%`** | **`100.0%`** | **`100.0%`** | **`100.0%`** | Added structured `rag_top_n` slicing in router output so 2-hop chaining locks onto top-N SQL winners regardless of SQL `LIMIT`. Avg latency: **`3.7s`**. |

> *Note: Achieving `12/12` on the golden suite validates zero regressions across core KPIs and high-risk analytical failure modes—forming the foundation of a continuous evaluation loop rather than a claim of infallible accuracy on unseen prompts.*

---

## 6. Interactive UI Previews

### Governed Text-to-SQL (`SQL_ONLY` — Auditable Query, Result Table & Auto-Chart)
![Governed SQL Query](conversational_bi/assets/ui_sql_query.png)
![SQL Result Table & Auto-Chart](conversational_bi/assets/ui_sql_chart.png)

### Hybrid 2-Hop Chaining & Cross-Lingual Portuguese Citations (`HYBRID`)
*SQL first identifies the worst-performing Q1 2018 region (`Northeast`, `21.2%` late across `1,877` orders), dynamically scopes the local Portuguese embedding search to that exact segment, and grounds every English takeaway in verifiable `order_id` receipts:*

![Hybrid 2-Hop Executive Answer](conversational_bi/assets/ui_hybrid_answer.png)
![Retrieved Portuguese Reviews & Order ID Grounding](conversational_bi/assets/ui_hybrid_reviews.png)

---

## 7. Key Engineering Decisions & Production Trade-Offs

### Data Engineering (dbt + DuckDB)
* **Resolving Many-to-Many GPS Fan-Out:** Collapsed `1,000,163` noisy coordinate pings to `19,015` unique zip prefixes via modal city/state (`mode()`) and centroid lat/lng (`avg()`), enabling accurate Haversine shipping distance calculations without row multiplication.
* **Exact Order-Grain Reconciliation:** Pre-aggregated multi-item checkouts (`stg_order_items`), split payments (`stg_order_payments`), and duplicate surveys (`qualify row_number()`) in Silver models so `fct_orders` reconciles 1:1 with `stg_orders` (`99,441` rows).
* **Shopper-Level LTV Modeling:** Separated checkout-level `customer_id` (`99,441`) from person-level `customer_unique_id` (`96,096`) to compute true repeat-purchase rates (`2.91%`) and lifetime spend tiers in `dim_customers`.
* **NLP-Aware String Normalization (`macros/clean_string.sql`):** Normalized categorical and geographic columns (lowercasing, accent stripping, sentinel null handling) while deliberately preserving Portuguese diacritics and casing in review text for downstream multilingual embeddings.
* **Automated Warehouse Validation (`dbt test`):** Enforced primary-key uniqueness, composite `(order_id, order_item_id)` singular grain tests, foreign-key referential integrity, and accepted-value domain checks across all layers.

### Applied AI, RAG & Governance
* **Analytical Completeness vs. RAG Signal-to-Noise:** Structured SQL queries run over all `99,441` orders for exact financial totals, while the RAG corpus filters to `38,935` meaningful written reviews (excluding `<10`-character noise like `"ok"` or `"..."`) so low-signal entries never dilute semantic retrieval.
* **Zero-Translation Cross-Lingual Retrieval:** Embedded original Portuguese reviews locally with Hugging Face's `intfloat/multilingual-e5-small` rather than paying to pre-translate ~39K rows—allowing English queries to retrieve Portuguese reviews directly in shared vector space and preserving original text for human auditing.
* **Right-Sized Exact Search Over Managed Vector DBs:** At `38,935 × 384` (`57 MB`), exact cosine similarity via NumPy after metadata pre-filtering runs in milliseconds with 100% exact recall and zero external vector-DB cost or operational overhead.
* **Engineering Restraint on Static SQL Guards:** Kept `sql_guard.py` focused on deterministic hard walls (read-only, Gold-only, direct fan-out) rather than fragile nested-subquery heuristics that risk false positives on valid N:1 slicing; nuanced grain rules live in `semantic_layer.yaml` and are verified through automated execution-accuracy evals.
* **Production-Grade API Resilience:** Implemented rate-limit-aware retry logic (`llm_retry.py`) that parses `429` retry-delay headers and handles transient `503` spikes cleanly under free-tier quotas.

---

## 8. Technology Stack

| Layer | Technologies |
| :--- | :--- |
| **Data Modeling & Quality** | `dbt Core`, `dbt-duckdb`, `dbt_utils`, Kimball Star Schema, Medallion Architecture |
| **Analytical Storage & Query** | `DuckDB` (OLAP, Read-Only Isolation), `Apache Parquet` / `PyArrow`, `Pandas` |
| **LLM & Agentic Orchestration** | `Google Gemini (gemini-3.5-flash-lite)`, Structured JSON Outputs, Multi-Route Agent, 2-Hop Chaining |
| **Embeddings & Cross-Lingual RAG** | `Hugging Face Hub`, `sentence-transformers` (`intfloat/multilingual-e5-small`), `PyTorch (MPS)`, `NumPy` |
| **Governance, Safety & Evals** | `sqlglot` (AST SQL Parsing), `PyYAML` Semantic Layer, Automated Execution-Accuracy & Citation Grounding Suite |
| **Presentation Layer** | `Streamlit` (Interactive Chat, Auto-Charting, Auditable Expanders) · *Tableau Executive Dashboard (in progress)* |

---

## 9. Repository Architecture Overview

```text
dbt_olist_data_pipeline/
├── models/
│   ├── staging/                    # Bronze: 8 cleaned staging views + source tests
│   ├── intermediate/               # Silver: 6 grain-alignment, LTV & Haversine models
│   └── marts/                      # Gold: 5 physical star-schema tables (fct_* & dim_*)
├── macros/                         # Reusable SQL macros (context-aware string normalization)
├── seeds/                          # Portuguese-to-English product category mapping
├── tests/                          # Custom singular grain-integrity assertions
├── docs/
│   └── data_dictionary.md          # Standardized Gold table grain & KPI definitions
└── conversational_bi/
    ├── semantic/                   # Schema extractor, snapshot & governed semantic_layer.yaml
    ├── src/                        # Router/2-hop agent, guarded SQL engine, AST guard, local RAG & retry wrapper
    ├── evals/                      # 12-case golden test set, automated runner & v1/v2/v3 report cards
    ├── assets/                     # Streamlit UI preview captures
    ├── app.py                      # Interactive Conversational BI web interface
    ├── README.md                   # Dedicated deep-dive on the Conversational BI module
    └── requirements.txt            # Python package specifications
```
