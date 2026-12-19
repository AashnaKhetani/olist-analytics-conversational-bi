import json
import os
from datetime import date, datetime
from decimal import Decimal
from pathlib import Path
import duckdb
import yaml
from dotenv import load_dotenv
from google import genai
from google.genai import types

from conversational_bi.src.sql_guard import validate_and_guard_sql
from conversational_bi.src.llm_retry import call_gemini_with_retry

load_dotenv()

BASE_DIR = Path(__file__).resolve().parents[1]
SEMANTIC_DIR = BASE_DIR / "semantic"


def find_duckdb_path() -> Path:
    repo_root = BASE_DIR.parent
    matches = list(repo_root.glob("*.duckdb")) + list(repo_root.parent.glob("*.duckdb"))
    if not matches:
        raise FileNotFoundError("Could not find olist_ecommerce_data.duckdb.")
    return matches[0]


def load_context_prompt() -> str:
    """Combine semantic_layer.yaml (rules) + schema_snapshot.json (live DB columns & values)."""
    rules_text = (SEMANTIC_DIR / "semantic_layer.yaml").read_text(encoding="utf-8")
    schema_data = json.loads((SEMANTIC_DIR / "schema_snapshot.json").read_text(encoding="utf-8"))

    # Compact, token-efficient schema view for the LLM
    schema_lines = [
        f"Database: {schema_data['database']} (schema: {schema_data['schema']})",
        f"Exact Date Bounds: {schema_data['date_range_brazil_time']['min_order_date']} "
        f"to {schema_data['date_range_brazil_time']['max_order_date']}",
    ]
    for tbl, info in schema_data["tables"].items():
        cols = ", ".join(f"{c['name']} ({c['type']})" for c in info["columns"])
        schema_lines.append(f"\nTable: {info['full_name']} ({info['row_count']:,} rows)")
        schema_lines.append(f"  Columns: {cols}")
        if info["top_distinct_values"]:
            for col, vals in info["top_distinct_values"].items():
                schema_lines.append(f"  Exact values for {col}: {vals}")

    return f"""You are a senior analytics engineer writing DuckDB SQL for Olist Brazilian E-Commerce.

=== BUSINESS RULES & SEMANTIC LAYER ===
{rules_text}

=== LIVE DUCKDB SCHEMA & SAMPLE VALUES ===
{"".join(line + chr(10) for line in schema_lines)}

STRICT OUTPUT RULES:
1. Return ONLY a single valid DuckDB SELECT (or WITH ... SELECT) query. No explanations, no markdown backticks.
2. Always qualify tables with `main.` (e.g., `main.fct_orders`).
3. Round currency and percentage outputs cleanly with ROUND(..., 2).
4. Give every output column a clear, human-readable alias.
"""


def _serialize_value(val):
    if isinstance(val, Decimal):
        return round(float(val), 2)
    if isinstance(val, (date, datetime)):
        return val.isoformat()
    return val


class TextToSQLEngine:
    def __init__(self):
        api_key = os.getenv("GEMINI_API_KEY")
        if not api_key:
            raise ValueError("Missing GEMINI_API_KEY in .env")
        self.model = os.getenv("LLM_MODEL", "gemini-3.5-flash-lite")
        self.client = genai.Client(api_key=api_key)
        self.db_path = find_duckdb_path()
        self.system_context = load_context_prompt()

    def _call_llm(self, prompt: str) -> str:
        return call_gemini_with_retry(self.client, self.model, prompt)


    def ask(self, question: str, max_retries: int = 2) -> dict:
        """Generate SQL -> Guard AST -> Dry-run EXPLAIN -> Execute -> Summarize."""
        con = duckdb.connect(str(self.db_path), read_only=True)
        last_error = None
        last_sql = None
        attempt_log = []

        try:
            for attempt in range(1, max_retries + 2):
                if last_error is None:
                    prompt = f"{self.system_context}\n\nUser Question: {question}\n\nDuckDB SQL:"
                else:
                    prompt = (
                        f"{self.system_context}\n\nUser Question: {question}\n\n"
                        f"Your previous SQL failed:\n{last_sql}\n\n"
                        f"Exact error to fix:\n{last_error}\n\n"
                        "Write a corrected DuckDB SELECT query ONLY:"
                    )

                raw_sql = self._call_llm(prompt)

                # Step 1: sqlglot Security & Grain Guard
                guard = validate_and_guard_sql(raw_sql)
                if not guard.is_valid:
                    last_sql = raw_sql
                    last_error = f"Security/Grain Guard rejected query: {guard.error}"
                    attempt_log.append({"attempt": attempt, "status": "guard_blocked", "error": last_error})
                    continue

                safe_sql = guard.safe_sql

                # Step 2: DuckDB Dry-Run (EXPLAIN) + Execute
                try:
                    con.execute(f"EXPLAIN {safe_sql}")
                    cursor = con.execute(safe_sql)
                    raw_rows = cursor.fetchall()
                    col_names = [desc[0] for desc in cursor.description]
                    rows = [
                        {col: _serialize_value(val) for col, val in zip(col_names, row)}
                        for row in raw_rows
                    ]
                    attempt_log.append({"attempt": attempt, "status": "success"})

                    # Step 3: Grounded Executive Summary (strictly from returned rows)
                    summary_prompt = f"""You are a senior BI analyst answering an executive question.
Use ONLY the exact numbers in the Query Results below—never invent or estimate numbers.
Currency is Brazilian Reais (R$). Keep the answer concise (2–4 sentences) and state any key filter assumption (e.g., delivered orders only).

Question: {question}
SQL Executed:
{safe_sql}

Query Results ({len(rows)} rows):
{json.dumps(rows[:25], indent=2)}
"""
                    answer = self._call_llm(summary_prompt)
                    return {
                        "success": True,
                        "question": question,
                        "sql": safe_sql,
                        "columns": col_names,
                        "rows": rows,
                        "answer": answer,
                        "attempts": attempt,
                        "attempt_log": attempt_log,
                    }

                except Exception as db_exc:
                    last_sql = safe_sql
                    last_error = f"DuckDB execution error: {db_exc}"
                    attempt_log.append({"attempt": attempt, "status": "db_error", "error": last_error})

            return {
                "success": False,
                "question": question,
                "sql": last_sql,
                "error": last_error,
                "attempts": max_retries + 1,
                "attempt_log": attempt_log,
            }
        finally:
            con.close()


if __name__ == "__main__":
    engine = TextToSQLEngine()

    demo_questions = [
        "What are the top 5 English product categories by realized GMV, along with their weighted freight-to-price percentage?",
        "What is the overall repeat customer rate, and what is the average realized lifetime spend across each customer spend tier?",
    ]

    for q in demo_questions:
        print("\n" + "=" * 70)
        print(f"Q: {q}")
        result = engine.ask(q)
        if result["success"]:
            print(f"Solved in {result['attempts']} attempt(s)\n")
            print("--- Guarded SQL ---")
            print(result["sql"])
            print("\n--- Rows Returned ---")
            for r in result["rows"][:10]:
                print(" ", r)
            print("\n--- Executive Answer ---")
            print(result["answer"])
        else:
            print(f"FAILED after {result['attempts']} attempts: {result['error']}")
