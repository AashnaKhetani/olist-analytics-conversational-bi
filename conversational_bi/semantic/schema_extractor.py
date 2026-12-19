""" 
This script inspects all 5 Gold tables in DuckDB and 
saves a clean JSON map that Gemini can read 
"""

import json
from pathlib import Path
import duckdb

GOLD_TABLES = [
    "fct_orders",
    "fct_order_items",
    "dim_customers",
    "dim_products",
    "dim_sellers",
]

# Columns where the AI needs to see exact text spellings (so it doesn't guess!)
CATEGORICAL_HINTS = {
    "fct_orders": [
        "order_status",
        "primary_payment_type",
        "installment_bracket",
        "review_score_trend",
    ],
    "fct_order_items": [
        "order_status",
    ],
    "dim_customers": [
        "customer_region_name",
        "customer_spend_tier",
    ],
    "dim_products": [
        "product_macro_category",
        "product_weight_tier",
        "product_category_name_english",
    ],
    "dim_sellers": [
        "seller_region_name",
    ],
}


def find_duckdb_path() -> Path:
    repo_root = Path(__file__).resolve().parents[2]
    matches = list(repo_root.glob("*.duckdb")) + list(repo_root.parent.glob("*.duckdb"))
    if not matches:
        raise FileNotFoundError("No .duckdb file found.")
    return matches[0]


def extract_schema() -> dict:
    db_path = find_duckdb_path()
    con = duckdb.connect(str(db_path), read_only=True)

    # Pull exact dataset date bounds so the AI never uses CURRENT_DATE (2026)
    date_bounds = con.execute("""
        SELECT
            CAST(MIN(order_purchased_date_brazil_time) AS VARCHAR),
            CAST(MAX(order_purchased_date_brazil_time) AS VARCHAR)
        FROM main.fct_orders
    """).fetchone()

    snapshot = {
        "database": db_path.name,
        "schema": "main",
        "date_range_brazil_time": {
            "min_order_date": date_bounds[0],
            "max_order_date": date_bounds[1],
        },
        "tables": {},
    }

    for table in GOLD_TABLES:
        full_name = f"main.{table}"
        row_count = con.execute(f"SELECT COUNT(*) FROM {full_name}").fetchone()[0]
        cols_raw = con.execute(f"DESCRIBE {full_name}").fetchall()
        columns = [{"name": c[0], "type": c[1]} for c in cols_raw]
        existing_col_names = {c["name"] for c in columns}

        sample_values = {}
        for col in CATEGORICAL_HINTS.get(table, []):
            if col not in existing_col_names:
                continue
            rows = con.execute(f"""
                SELECT {col}, COUNT(*) AS n
                FROM {full_name}
                WHERE {col} IS NOT NULL
                GROUP BY 1
                ORDER BY n DESC
                LIMIT 15
            """).fetchall()
            sample_values[col] = [r[0] for r in rows]

        snapshot["tables"][table] = {
            "full_name": full_name,
            "row_count": row_count,
            "columns": columns,
            "top_distinct_values": sample_values,
        }

    con.close()
    return snapshot


if __name__ == "__main__":
    data = extract_schema()
    out_path = Path(__file__).resolve().parent / "schema_snapshot.json"
    out_path.write_text(json.dumps(data, indent=2), encoding="utf-8")
    print(f"Saved live schema map to: {out_path}")
    print(f"Date bounds: {data['date_range_brazil_time']}")
    for tbl, info in data["tables"].items():
        print(f"  - {tbl}: {info['row_count']:,} rows, {len(info['columns'])} columns")
