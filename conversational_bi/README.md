# Olist Conversational BI (Text-to-SQL + Cross-Lingual RAG)

A zero-cost, governed Conversational BI layer built on top of the **Olist dbt Gold Star Schema** (`DuckDB`, `2016-09-04` to `2018-10-17`). Users ask business questions in plain English and get verified SQL answers, auto-generated charts, and cited Portuguese customer reviews translated into grounded takeaways—with deterministic guardrails and an automated evaluation suite.

## Architecture

```text
User Question (English)
        │
        ▼
┌──────────────────────────────────────────────────────────┐
│  1. Intent Router (agent.py — gemini-3.5-flash-lite)     │
│     Classifies into: SQL_ONLY | REVIEW_RAG | HYBRID |    │
│                      OUT_OF_SCOPE                        │
│     Extracts metadata filters + rag_top_n                │
└───────┬───────────────────────┬──────────────────────────┘
        │                       │
        │ SQL_ONLY / HYBRID     │ REVIEW_RAG / HYBRID
        ▼                       ▼
┌──────────────────────┐  ┌────────────────────────────────┐
│ 2. Text-to-SQL       │  │ 3. Cross-Lingual Review RAG    │
│    (sql_engine.py)   │  │    (review_rag.py)             │
│  • schema_snapshot   │  │  • 38,935 clean PT reviews     │
│  • semantic_layer    │  │  • intfloat/multilingual-e5    │
│  • sqlglot AST guard │  │    -small (local MPS / NumPy)  │
│  • 3-attempt autofix │  │  • Metadata pre-filtering      │
│  • Read-only DuckDB  │  │  • 2-hop SQL→RAG region chain  │
└──────────┬───────────┘  └───────────────┬────────────────┘
           │                              │
           └──────────────┬───────────────┘
                          ▼
┌──────────────────────────────────────────────────────────┐
│  4. Grounded Synthesizer & Streamlit UI (app.py)         │
│     • Executive answer with verified order_id citations  │
│     • Expandable Guarded SQL, result table & auto-chart  │
│     • Expandable retrieved Portuguese review cards       │
└──────────────────────────────────────────────────────────┘
```

## Key Capabilities & Engineering Safeguards

- **Governed Semantic Layer (`semantic/semantic_layer.yaml`):** Standardizes business definitions across SQL and BI—including realized GMV (`R$ 15.42M` across `96,478` delivered orders) vs. gross GMV (`R$ 15.84M`), weighted freight-to-price ratios, customer cohort LTV rules, and automatic `dim_products` joins so anonymized product hashes are paired with readable English categories.
- **Deterministic SQL Guardrail (`src/sql_guard.py`):** Uses `sqlglot` AST parsing before execution to enforce read-only `SELECT` statements, restrict queries to the 5 Gold mart tables, block `CURRENT_DATE` against historical data, prevent direct fact-to-fact fan-out (`fct_orders` × `fct_order_items`), and block LTV fan-out on `dim_customers`. Failed checks feed the exact error back to the LLM for self-correction (up to 3 attempts).
- **Cross-Lingual Local RAG (`src/review_rag.py`):** Embeds `38,935` meaningful Portuguese written reviews (filtering out reviews under 10 characters or lacking a 3-letter word) using `intfloat/multilingual-e5-small` into a `57 MB` local NumPy vector matrix. Supports English-to-Portuguese semantic search combined with exact metadata pre-filtering (region, date range, star score, late delivery, non-delivered status) at zero vector-DB hosting cost.
- **2-Hop Hybrid Chaining (`src/agent.py`):** For combined quantitative + qualitative questions (e.g., *"Which region had the highest late-delivery rate in Q1 2018, and what were customers complaining about?"*), SQL discovers the winning region(s) first, slices to `rag_top_n`, and automatically scopes the Portuguese review search to that exact segment.
- **Resilient Free-Tier API Wrapper (`src/llm_retry.py`):** Parses Google AI Studio `429` retry-delay headers and handles transient `503` spikes with backoff so batch evaluation runs cleanly within the 15 RPM free tier.

## Automated Evaluation Progression

Rather than relying on manual spot-checks, `evals/run_evals.py` grades the system against a 12-case golden test set (`evals/golden_set.json`) covering core KPIs, grain traps, cohort LTV fan-out, cross-fact joins, out-of-range dates, contradictory RAG filters, 2-hop chaining, and prompt injection.

| Iteration | Overall Pass | Router | SQL Execution Accuracy | RAG Grounding & Filters | Security Guardrails | Key Change |
| :--- | :---: | :---: | :---: | :---: | :---: | :--- |
| **v1 Baseline** ([report](evals/eval_report_v1_baseline.md)) | `9/12 (75.0%)` | `100.0%` | `66.7%` | `100.0%` | `100.0%` | Initial end-to-end build; exposed 3 silent SQL business-logic bugs (`sql_02`, `sql_05`, `sql_06`). |
| **v2** ([report](evals/eval_report_v2.md)) | `11/12 (91.7%)` | `100.0%` | `88.9%` | `100.0%` | `100.0%` | Passed raw user prompt on `SQL_ONLY` (eliminating router paraphrasing) and added explicit grain/cohort rules in `semantic_layer.yaml`. Fixed `sql_05` and `sql_06`. |
| **v3 (Pre-`rag_top_n`)** | `11/12 (91.7%)` | `100.0%` | `100.0%` | `66.7%` | `100.0%` | Fixed conflicting `is_delivered_order = true` default on `product_revenue_ex_shipping` (`sql_02` fixed); exposed 2-hop over-broadening when SQL returns all 5 regions without `LIMIT 1`. |
| **v3 Final** ([report](evals/eval_report.md)) | **`12/12 (100.0%)`** | **`100.0%`** | **`100.0%`** | **`100.0%`** | **`100.0%`** | Added `rag_top_n` to router output so 2-hop chaining slices to the top-N SQL winners regardless of SQL `LIMIT`. Average latency: `3.7s`. |

*Note: 100% pass rate on the 12-case golden suite verifies zero regressions across core KPIs and high-risk analytical traps; unseen natural-language phrasings can still surface new edge cases, which are continuously added to `golden_set.json`.*

## Key Design Trade-Offs

- **SQL vs. RAG Corpus Scope:** Structured SQL queries run across all `99,441` orders and `112,650` line items for exact financial reconciliation, while the RAG index deliberately filters to `38,935` written reviews with substantive text so noise like `"ok"` or `"..."` doesn't dilute semantic search.
- **Simple Static Guard + Automated Evals:** `sql_guard.py` enforces deterministic hard walls (read-only, Gold-only, direct fan-out) rather than complex nested-subquery heuristics that risk false positives on valid N:1 slicing; nuanced grain rules live in `semantic_layer.yaml` and are verified by execution-accuracy evals.
- **Exact NumPy Search Over a Hosted Vector DB:** At `38,935` vectors (`384` dims, `57 MB`), exact cosine similarity via NumPy after metadata pre-filtering runs in milliseconds locally with zero infrastructure overhead or ANN recall loss.

## UI Preview

### 1. Governed Text-to-SQL (`SQL_ONLY` — Query & Auto-Chart)
![Governed SQL Query](assets/ui_sql_query.png)
![SQL Result Table & Auto-Chart](assets/ui_sql_chart.png)

### 2. Hybrid 2-Hop Chaining & Cross-Lingual Citations (`HYBRID`)
![Hybrid 2-Hop Executive Answer](assets/ui_hybrid_answer.png)
![Retrieved Portuguese Reviews & Order ID Grounding](assets/ui_hybrid_reviews.png)


## Quickstart

Run all commands from the `dbt_olist_data_pipeline/` directory after building the dbt Gold marts (`dbt build`):

```bash
# 1. Install dependencies
pip install -r conversational_bi/requirements.txt

# 2. Configure API key
cp conversational_bi/.env.example .env
# Edit .env and add your GEMINI_API_KEY

# 3. Extract Gold schema snapshot & build local review embeddings (~1-2 min on Apple Silicon)
python -m conversational_bi.semantic.schema_extractor
python -m conversational_bi.src.build_review_corpus

# 4. Launch the Streamlit app
streamlit run conversational_bi/app.py

# 5. Run the automated 12-case eval suite
python -m conversational_bi.evals.run_evals
```
