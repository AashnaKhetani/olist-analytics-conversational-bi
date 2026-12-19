#wrapping the review select in a raw_reviews CTE and keeping only comments with at 
# least 10 characters and a real word (3+ letters)

from pathlib import Path
import duckdb

BASE_DIR = Path(__file__).resolve().parents[1]
DATA_DIR = BASE_DIR / "data"
DATA_DIR.mkdir(parents=True, exist_ok=True)


def find_duckdb_path() -> Path:
    repo_root = BASE_DIR.parent
    matches = list(repo_root.glob("*.duckdb")) + list(repo_root.parent.glob("*.duckdb"))
    if not matches:
        raise FileNotFoundError("Could not find olist_ecommerce_data.duckdb.")
    return matches[0]


def build_corpus() -> None:
    db_path = find_duckdb_path()
    out_path = DATA_DIR / "reviews_corpus.parquet"
    con = duckdb.connect(str(db_path), read_only=True)

    # Pre-aggregate line-item categories to order_id grain first (no fact-to-fact fan-out!)
    query = f"""
        COPY (
            WITH order_categories AS (
                SELECT
                    i.order_id,
                    STRING_AGG(DISTINCT p.product_macro_category, ', ') AS macro_categories,
                    STRING_AGG(DISTINCT p.product_category_name_english, ', ') AS product_categories
                FROM main.fct_order_items AS i
                INNER JOIN main.dim_products AS p
                    ON i.product_id = p.product_id
                GROUP BY i.order_id
            ),
            raw_reviews AS (
                SELECT
                    o.order_id,
                    o.order_status,
                    o.is_delivered_order,
                    o.is_delivered_late,
                    o.delivery_delay_days,
                    CAST(o.order_purchased_date_brazil_time AS VARCHAR) AS order_date,
                    SUBSTR(CAST(o.order_purchased_date_brazil_time AS VARCHAR), 1, 7) AS order_month,
                    o.latest_review_score,
                    c.customer_state,
                    c.customer_region_name,
                    COALESCE(oc.macro_categories, 'No Items') AS macro_categories,
                    COALESCE(oc.product_categories, 'No Items') AS product_categories,
                    CONCAT_WS(
                        ' — ',
                        NULLIF(TRIM(o.review_comment_title), ''),
                        NULLIF(TRIM(o.review_comment_message), '')
                    ) AS review_text
                FROM main.fct_orders AS o
                LEFT JOIN main.dim_customers AS c
                    ON o.customer_unique_id = c.customer_unique_id
                LEFT JOIN order_categories AS oc
                    ON o.order_id = oc.order_id
                WHERE o.has_review = TRUE
                  AND (
                      NULLIF(TRIM(o.review_comment_title), '') IS NOT NULL
                      OR NULLIF(TRIM(o.review_comment_message), '') IS NOT NULL
                  )
            )
            SELECT *
            FROM raw_reviews
            WHERE LENGTH(TRIM(review_text)) >= 10
              AND REGEXP_MATCHES(review_text, '[A-Za-zÀ-ÿ]{{3,}}')
        ) TO '{out_path.as_posix()}' (FORMAT PARQUET);
    """

    con.execute(query)

    stats = con.execute(f"""
        SELECT
            COUNT(*) AS written_reviews,
            COUNT(*) FILTER (WHERE latest_review_score <= 2) AS low_score_reviews,
            COUNT(*) FILTER (WHERE is_delivered_late = TRUE) AS late_delivery_reviews,
            COUNT(*) FILTER (WHERE is_delivered_order = FALSE) AS non_delivered_reviews
        FROM read_parquet('{out_path.as_posix()}')
    """).fetchone()

    sample = con.execute(f"""
        SELECT order_date, customer_region_name, latest_review_score, macro_categories, LEFT(review_text, 90)
        FROM read_parquet('{out_path.as_posix()}')
        WHERE is_delivered_late = TRUE AND latest_review_score = 1
        LIMIT 3
    """).fetchall()

    con.close()

    print(f"Saved clean review corpus to: {out_path}")
    print(f"  Written reviews:       {stats[0]:,}")
    print(f"  1–2 star reviews:      {stats[1]:,}")
    print(f"  Late-delivery reviews: {stats[2]:,}")
    print(f"  Non-delivered reviews: {stats[3]:,}")
    print("\n--- Sample 1-star late-delivery reviews (raw Portuguese) ---")
    for row in sample:
        print(" ", row)


if __name__ == "__main__":
    build_corpus()