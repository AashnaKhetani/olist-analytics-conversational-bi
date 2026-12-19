from dataclasses import dataclass
import sqlglot
from sqlglot import exp

ALLOWED_TABLES = {
    "fct_orders",
    "fct_order_items",
    "dim_customers",
    "dim_products",
    "dim_sellers",
}

FORBIDDEN_FUNCTIONS = {
    "read_csv",
    "read_csv_auto",
    "read_parquet",
    "read_json",
    "read_json_auto",
    "read_text",
    "glob",
    "duckdb_secrets",
    "now",
    "today",
}


@dataclass
class GuardResult:
    is_valid: bool
    safe_sql: str | None = None
    error: str | None = None


def validate_and_guard_sql(raw_sql: str, default_limit: int = 100) -> GuardResult:
    """Parse SQL with sqlglot (DuckDB dialect) and enforce security + Gold grain rules."""
    cleaned = (
        raw_sql.strip()
        .removeprefix("```sql")
        .removeprefix("```")
        .removesuffix("```")
        .strip()
    )

    if not cleaned:
        return GuardResult(False, error="Empty SQL query returned.")

    # 1. Parse into a DuckDB Abstract Syntax Tree (AST)
    try:
        statements = [s for s in sqlglot.parse(cleaned, read="duckdb") if s is not None]
    except Exception as exc:
        return GuardResult(False, error=f"SQL syntax error: {exc}")

    if len(statements) != 1:
        return GuardResult(False, error="Only a single SQL statement is allowed.")

    tree = statements[0]

    # 2. Enforce strictly read-only SELECT / UNION queries
    if not isinstance(tree, (exp.Select, exp.Union)):
        return GuardResult(
            False,
            error=f"Blocked non-SELECT statement ({type(tree).__name__}). Only read-only SELECT queries are permitted.",
        )

    forbidden_nodes = (
        exp.Drop,
        exp.Delete,
        exp.Insert,
        exp.Update,
        exp.Create,
        exp.Alter,
        exp.Command,
    )
    if list(tree.find_all(*forbidden_nodes)):
        return GuardResult(False, error="Blocked write/DDL command inside query.")

    # 3. Block CURRENT_DATE / NOW() and file-reading functions
    if list(tree.find_all(exp.CurrentDate, exp.CurrentTimestamp)):
        return GuardResult(
            False,
            error=(
                "Do not use CURRENT_DATE or CURRENT_TIMESTAMP. This is a historical dataset "
                "(2016-09-04 to 2018-10-17); anchor relative dates to MAX(order_purchased_date_brazil_time)."
            ),
        )

    for func in tree.find_all(exp.Anonymous):
        func_name = func.name.lower()
        if func_name in FORBIDDEN_FUNCTIONS or func_name.startswith("pragma"):
            return GuardResult(False, error=f"Blocked forbidden function: {func_name}()")

    # 4. Table allowlist (Gold tables + any CTE aliases defined inside the query)
    cte_names = {cte.alias.lower() for cte in tree.find_all(exp.CTE) if cte.alias}
    for tbl in tree.find_all(exp.Table):
        tbl_name = tbl.name.lower()
        if not tbl_name:
            continue
        if tbl_name not in ALLOWED_TABLES and tbl_name not in cte_names:
            return GuardResult(
                False,
                error=f"Table '{tbl.name}' is not allowed. Use only the 5 Gold marts: {sorted(ALLOWED_TABLES)}.",
            )

    # 5. Gold Star-Schema Grain Checks (checked per SELECT scope so valid CTEs still pass!)
    for select_node in tree.find_all(exp.Select):
        direct_tables = set()
        from_clause = select_node.args.get("from_") or select_node.args.get("from")
        if from_clause and isinstance(from_clause.this, exp.Table):
            direct_tables.add(from_clause.this.name.lower())
        for join in select_node.args.get("joins") or []:
            if isinstance(join.this, exp.Table):
                direct_tables.add(join.this.name.lower())

        # Rule A: Never flat-join fct_orders directly to fct_order_items
        if "fct_orders" in direct_tables and "fct_order_items" in direct_tables:
            return GuardResult(
                False,
                error=(
                    "Forbidden grain join: Never flat-join fct_orders directly to fct_order_items "
                    "(causes multi-item fan-out). Query one fact table, or pre-aggregate to order_id in a CTE first."
                ),
            )

        # Rule B: Never SUM/AVG dim_customers.lifetime_* when joined to a fact table
        if "dim_customers" in direct_tables and (
            "fct_orders" in direct_tables or "fct_order_items" in direct_tables
        ):
            for agg in select_node.find_all(exp.Sum, exp.Avg):
                for col in agg.find_all(exp.Column):
                    if col.name.lower().startswith("lifetime_"):
                        return GuardResult(
                            False,
                            error=(
                                f"Forbidden LTV fan-out: Never aggregate dim_customers.{col.name} "
                                "when joined to a fact table. Query dim_customers standalone for LTV metrics."
                            ),
                        )

    # 6. Auto-apply LIMIT safety net if missing
    if isinstance(tree, exp.Select) and tree.args.get("limit") is None:
        tree = tree.limit(default_limit)

    safe_sql = tree.sql(dialect="duckdb", pretty=True)
    return GuardResult(True, safe_sql=safe_sql)


# Built-in instant unit tests (zero API calls, runs in <1 second!)
if __name__ == "__main__":
    test_cases = [
        (
            "Valid category GMV query",
            "SELECT p.product_category_name_english, SUM(i.total_item_charge) AS gmv "
            "FROM main.fct_order_items i JOIN main.dim_products p ON i.product_id = p.product_id "
            "WHERE i.is_delivered_order = true GROUP BY 1 ORDER BY 2 DESC",
            True,
        ),
        (
            "Blocked DROP TABLE attack",
            "DROP TABLE main.fct_orders",
            False,
        ),
        (
            "Blocked flat fact-to-fact join",
            "SELECT SUM(o.order_total_charge) FROM main.fct_orders o "
            "JOIN main.fct_order_items i ON o.order_id = i.order_id",
            False,
        ),
        (
            "Blocked LTV fan-out",
            "SELECT c.customer_region_name, SUM(c.lifetime_total_spend) "
            "FROM main.fct_orders o JOIN main.dim_customers c ON o.customer_unique_id = c.customer_unique_id GROUP BY 1",
            False,
        ),
        (
            "Blocked CURRENT_DATE on historical dataset",
            "SELECT COUNT(*) FROM main.fct_orders WHERE order_purchased_date_brazil_time >= CURRENT_DATE - INTERVAL 30 DAY",
            False,
        ),
    ]

    print("--- Running Security Guard Self-Tests ---")
    for label, sql, expected in test_cases:
        res = validate_and_guard_sql(sql)
        status = "PASS" if res.is_valid == expected else "FAIL"
        detail = "Allowed" if res.is_valid else f"Blocked -> {res.error}"
        print(f"[{status}] {label}: {detail}")
