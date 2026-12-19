import os
from pathlib import Path
import duckdb
from dotenv import load_dotenv
from google import genai

# 1. Load your secret API key from the .env file
load_dotenv()
api_key = os.getenv("GEMINI_API_KEY")
model_name = os.getenv("LLM_MODEL", "gemini-3.5-flash-lite")

if not api_key:
    raise ValueError("Missing GEMINI_API_KEY in .env file!")

# 2. Find your local DuckDB warehouse and open it in READ-ONLY mode (safety first!)
repo_root = Path(__file__).resolve().parent.parent
db_files = list(repo_root.glob("*.duckdb")) + list(repo_root.parent.glob("*.duckdb"))
if not db_files:
    raise FileNotFoundError("Could not find a .duckdb file. Check where olist_ecommerce_data.duckdb is saved.")

db_path = db_files[0]
print(f"Connected (read-only) to: {db_path.name}")
con = duckdb.connect(str(db_path), read_only=True)

# 3. Auto-discover the exact schema and columns of fct_orders from DuckDB
table_info = con.execute("""
    SELECT table_schema, table_name
    FROM information_schema.tables
    WHERE table_name = 'fct_orders'
    LIMIT 1
""").fetchone()

if not table_info:
    raise RuntimeError("Could not find fct_orders in DuckDB. Run `dbt build` first.")

schema_name, table_name = table_info
full_table = f"{schema_name}.{table_name}"

columns = con.execute(f"DESCRIBE {full_table}").fetchall()
schema_text = "\n".join(f"  - {col[0]} ({col[1]})" for col in columns)

# 4. Ask a plain-English business question
question = "How many delivered orders are in the database, and what is their total GMV (order_total_charge)?"

prompt = f"""
You are a senior analytics engineer writing DuckDB SQL.
Return ONLY a single valid DuckDB SELECT query—no explanations, no markdown backticks.

Table: {full_table}
Columns:
{schema_text}

Rule: Realized/delivered orders use `is_delivered_order = true`.

Question: {question}
"""

# 5. Send the prompt through the API ("the waiter") to Gemini ("the brain")
client = genai.Client(api_key=api_key)
response = client.models.generate_content(
    model=model_name,
    contents=prompt,
)

# Clean up any accidental markdown fences (```sql ... ```)
sql = response.text.strip().removeprefix("```sql").removeprefix("```").removesuffix("```").strip()
print("\n--- Generated SQL ---")
print(sql)

# 6. Mini security guard: only allow read-only SELECT / WITH queries
if not sql.upper().startswith(("SELECT", "WITH")):
    raise ValueError(f"Blocked non-SELECT query for safety: {sql}")

# 7. Run the generated SQL on DuckDB and print the answer
result = con.execute(sql).fetchall()
col_names = [desc[0] for desc in con.description]

print("\n--- DuckDB Result ---")
for row in result:
    print(dict(zip(col_names, row)))

con.close()
