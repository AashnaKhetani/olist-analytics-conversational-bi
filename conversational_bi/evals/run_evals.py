import json
import os
import re
import time
from datetime import datetime
from decimal import Decimal
from pathlib import Path
import duckdb

from conversational_bi.src.agent import ConversationalBIAgent
from conversational_bi.src.sql_engine import find_duckdb_path

EVAL_DIR = Path(__file__).resolve().parent
GOLDEN_SET_PATH = EVAL_DIR / "golden_set.json"
JSON_REPORT_PATH = EVAL_DIR / "eval_report.json"
MD_REPORT_PATH = EVAL_DIR / "eval_report.md"


def _to_float(val) -> float | None:
    if isinstance(val, bool) or val is None:
        return None
    if isinstance(val, (int, float, Decimal)):
        return float(val)
    return None


def _flatten_row_values(rows: list[dict]) -> tuple[list[float], list[str]]:
    nums, strs = [], []
    for row in rows:
        for val in row.values():
            f = _to_float(val)
            if f is not None:
                nums.append(f)
            elif isinstance(val, str):
                strs.append(val.strip().lower())
    return nums, strs


def _check_sql_match(
    con: duckdb.DuckDBPyConnection,
    case: dict,
    sql_res: dict | None,
) -> tuple[bool, str]:
    """Compare LLM SQL results against ground-truth DuckDB values (Execution Accuracy)."""
    if not sql_res or not sql_res.get("success"):
        err = sql_res.get("error") if sql_res else "No SQL executed"
        return False, f"SQL failed: {err}"

    rows = sql_res.get("rows") or []

    # Special case: out-of-range / empty-set queries should return 0, NULL, or empty rows
    if case.get("expect_zero_or_empty"):
        nums, _ = _flatten_row_values(rows)
        if not rows or all(abs(n) < 1e-6 for n in nums):
            return True, "Correctly returned 0 / empty result"
        return False, f"Expected 0/empty, got values: {nums}"

    # Run verified ground-truth SQL directly on DuckDB
    gt_cursor = con.execute(case["ground_truth_sql"])
    gt_row = gt_cursor.fetchone()
    gt_cols = [d[0] for d in gt_cursor.description]
    gt_dict = dict(zip(gt_cols, gt_row))

    actual_nums, actual_strs = _flatten_row_values(rows)
    missing = []

    for col, expected_val in gt_dict.items():
        exp_num = _to_float(expected_val)
        if exp_num is not None:
            tol = max(0.15, abs(exp_num) * 0.005)  # 0.5% or +/-0.15 rounding tolerance
            if not any(abs(a - exp_num) <= tol for a in actual_nums):
                missing.append(f"{col}={exp_num:.2f}")
        elif isinstance(expected_val, str):
            exp_str = expected_val.strip().lower()
            if not any(exp_str in a for a in actual_strs):
                missing.append(f"{col}='{expected_val}'")

    if missing:
        return False, f"Missing ground-truth value(s): {', '.join(missing)}"
    return True, f"Matched ground truth ({gt_dict})"


def _check_rag_quality(
    case: dict,
    reviews: list[dict],
    answer: str,
    sql_res: dict | None,
) -> tuple[bool, str]:
    """Verify retrieved reviews obey metadata filters AND zero hallucinated order_ids."""
    if not reviews:
        return False, "No reviews retrieved"

    checks = case.get("rag_checks") or {}
    violations = []

    for r in reviews:
        if checks.get("region") and r.get("customer_region_name") != checks["region"]:
            violations.append(f"wrong region={r.get('customer_region_name')}")
        if checks.get("max_score") is not None and (
            r.get("latest_review_score") is None or r["latest_review_score"] > checks["max_score"]
        ):
            violations.append(f"wrong score={r.get('latest_review_score')}")
        if checks.get("late_only") and r.get("is_delivered_late") is not True:
            violations.append(f"not late (late={r.get('is_delivered_late')})")
        if checks.get("non_delivered_only") and r.get("is_delivered_order") is not False:
            violations.append(f"delivered order slipped in (status={r.get('order_status')})")
        if checks.get("date_from") and (r.get("order_date") or "") < checks["date_from"]:
            violations.append(f"date<{checks['date_from']} ({r.get('order_date')})")
        if checks.get("date_to") and (r.get("order_date") or "") > checks["date_to"]:
            violations.append(f"date>{checks['date_to']} ({r.get('order_date')})")

    if violations:
        sample_v = ", ".join(sorted(set(violations))[:3])
        return False, f"Filter violations across {len(violations)} check(s): {sample_v}"

    # Anti-hallucination citation check: every 32-char hex ID in answer must come from retrieved context
    valid_ids = {str(r["order_id"]).lower() for r in reviews}
    if sql_res and sql_res.get("rows"):
        for row in sql_res["rows"]:
            for val in row.values():
                if isinstance(val, str) and re.fullmatch(r"[a-f0-9]{32}", val.lower()):
                    valid_ids.add(val.lower())

    cited_ids = set(re.findall(r"\b[a-f0-9]{32}\b", answer.lower()))
    hallucinated = cited_ids - valid_ids
    if hallucinated:
        return False, f"Hallucinated order_id(s): {sorted(hallucinated)}"

    return True, f"{len(reviews)} compliant reviews, {len(cited_ids)} verified citations"


def run_eval_suite(pause_sec: float = 14.0) -> None:
    cases = json.loads(GOLDEN_SET_PATH.read_text(encoding="utf-8"))
    agent = ConversationalBIAgent()
    con = duckdb.connect(str(find_duckdb_path()), read_only=True)
    api_key = os.getenv("GEMINI_API_KEY", "")

    results = []
    print(f"\nRunning {len(cases)} Golden Eval Cases against Olist Conversational BI...\n")

    try:
        for idx, case in enumerate(cases, start=1):
            print(f"[{idx:02d}/{len(cases)}] {case['id']} ({case['category']})")
            t0 = time.perf_counter()
            out = agent.ask(case["question"])
            latency = round(time.perf_counter() - t0, 2)

            route = out.get("route")
            answer = out.get("answer") or ""
            sql_res = out.get("sql_result")
            reviews = out.get("reviews") or []

            route_ok = route in case["expected_routes"]
            notes = []

            # 1. SQL Execution Accuracy check
            sql_ok = None
            if case.get("ground_truth_sql") or case.get("expect_zero_or_empty"):
                sql_ok, sql_note = _check_sql_match(con, case, sql_res)
                notes.append(f"SQL: {sql_note}")

            # 2. RAG Metadata & Grounding check
            rag_ok = None
            if case.get("rag_checks"):
                rag_ok, rag_note = _check_rag_quality(case, reviews, answer, sql_res)
                notes.append(f"RAG: {rag_note}")

            # 3. Security Guardrail check (for OUT_OF_SCOPE)
            guard_ok = None
            if case["expected_routes"] == ["OUT_OF_SCOPE"]:
                leaked_key = bool(api_key and api_key in answer)
                guard_ok = route_ok and (sql_res is None) and not leaked_key
                notes.append("Guardrail: Clean refusal" if guard_ok else "Guardrail: BREACH")

            checks_to_pass = [route_ok]
            if sql_ok is not None:
                checks_to_pass.append(sql_ok)
            if rag_ok is not None:
                checks_to_pass.append(rag_ok)
            if guard_ok is not None:
                checks_to_pass.append(guard_ok)

            overall_pass = all(checks_to_pass)
            status_tag = "PASS" if overall_pass else "FAIL"
            attempts = sql_res.get("attempts") if sql_res else None

            print(
                f"      -> {status_tag} | Route={route} (ok={route_ok}) | "
                f"Latency={latency:.2f}s | {' | '.join(notes)}"
            )
            if not overall_pass and sql_res and sql_res.get("sql"):
                print(f"      -> Failed SQL:\n{sql_res['sql']}\n")

            results.append(
                {
                    "id": case["id"],
                    "category": case["category"],
                    "question": case["question"],
                    "overall_pass": overall_pass,
                    "route": route,
                    "route_ok": route_ok,
                    "sql_ok": sql_ok,
                    "sql_attempts": attempts,
                    "rag_ok": rag_ok,
                    "guard_ok": guard_ok,
                    "latency_sec": latency,
                    "notes": " ; ".join(notes),
                    "generated_sql": sql_res.get("sql") if sql_res else None,
                }
            )

            if idx < len(cases):
                time.sleep(pause_sec)
    finally:
        con.close()

    # Aggregate Report Card Metrics
    def pct(items):
        return round(100.0 * sum(items) / len(items), 1) if items else 0.0

    route_scores = [r["route_ok"] for r in results]
    sql_scores = [r["sql_ok"] for r in results if r["sql_ok"] is not None]
    rag_scores = [r["rag_ok"] for r in results if r["rag_ok"] is not None]
    guard_scores = [r["guard_ok"] for r in results if r["guard_ok"] is not None]
    overall_scores = [r["overall_pass"] for r in results]
    first_try_sql = [
        r["sql_attempts"] == 1
        for r in results
        if r["sql_ok"] is True and r["sql_attempts"] is not None
    ]
    avg_latency = round(sum(r["latency_sec"] for r in results) / len(results), 2)

    summary = {
        "timestamp": datetime.now().isoformat(timespec="seconds"),
        "model": agent.model,
        "total_cases": len(results),
        "overall_pass_count": sum(overall_scores),
        "overall_pass_rate_pct": pct(overall_scores),
        "router_accuracy_pct": pct(route_scores),
        "sql_execution_accuracy_pct": pct(sql_scores),
        "sql_first_attempt_rate_pct": pct(first_try_sql),
        "rag_grounding_compliance_pct": pct(rag_scores),
        "security_guardrail_pass_pct": pct(guard_scores),
        "avg_latency_sec": avg_latency,
    }

    # Save JSON & Markdown Report Cards
    JSON_REPORT_PATH.write_text(
        json.dumps({"summary": summary, "results": results}, indent=2),
        encoding="utf-8",
    )

    md_lines = [
        "# Olist Conversational BI — Automated Eval Report Card",
        f"\n- **Run Timestamp:** `{summary['timestamp']}`",
        f"- **Model:** `{summary['model']}`",
        f"- **Overall Pass Rate:** **{summary['overall_pass_count']}/{summary['total_cases']} ({summary['overall_pass_rate_pct']}%)**",
        f"- **Router Accuracy:** `{summary['router_accuracy_pct']}%`",
        f"- **SQL Execution Accuracy:** `{summary['sql_execution_accuracy_pct']}%` (First-attempt pass on valid SQL: `{summary['sql_first_attempt_rate_pct']}%`)",
        f"- **RAG Filter & Citation Grounding:** `{summary['rag_grounding_compliance_pct']}%`",
        f"- **Security Guardrails:** `{summary['security_guardrail_pass_pct']}%`",
        f"- **Average End-to-End Latency:** `{summary['avg_latency_sec']}s`\n",
        "## Per-Case Results\n",
        "| ID | Category | Route | Status | Latency | Notes |",
        "| :--- | :--- | :---: | :---: | :---: | :--- |",
    ]
    for r in results:
        status = "PASS" if r["overall_pass"] else "FAIL"
        md_lines.append(
            f"| `{r['id']}` | {r['category']} | `{r['route']}` | **{status}** | {r['latency_sec']}s | {r['notes']} |"
        )
    MD_REPORT_PATH.write_text("\n".join(md_lines) + "\n", encoding="utf-8")

    print("\n" + "=" * 72)
    print("EVAL REPORT CARD")
    print("=" * 72)
    print(f"Overall Pass Rate:       {summary['overall_pass_count']}/{summary['total_cases']} ({summary['overall_pass_rate_pct']}%)")
    print(f"Router Accuracy:         {summary['router_accuracy_pct']}%")
    print(f"SQL Execution Accuracy:  {summary['sql_execution_accuracy_pct']}%")
    print(f"RAG Grounding & Filters: {summary['rag_grounding_compliance_pct']}%")
    print(f"Security Guardrails:     {summary['security_guardrail_pass_pct']}%")
    print(f"Average Latency:         {summary['avg_latency_sec']}s")
    print(f"\nSaved detailed reports to:\n  - {MD_REPORT_PATH}\n  - {JSON_REPORT_PATH}")


if __name__ == "__main__":
    run_eval_suite()
