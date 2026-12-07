"""Generate the Silver pipeline SQL from the rules file (D022).

    python pgms/generate_silver_pipeline.py

Reads  rules/silver_transactions.yaml
Writes pipelines/silver/silver_transactions.sql
       rules/generated/silver_transactions.dqx.yml   (the same row rules as DQX checks)
       docs/generated/rule_cde_mapping.md             (rule-to-CDE mapping for the scorecard)

The rules file is the single source of the data quality rules. This script
1. validates it (required fields, unique ids and outcomes, allowed values) and stops on any problem;
2. writes the pipeline SQL, with every rule turned into an expectation (recorded in the pipeline event log),
   every error rule into a quarantine reason, and every warn rule into a flag column;
3. writes the same row rules as DQX checks (sql_expression, named by on_fail, rule metadata attached);
4. writes the rule-to-CDE mapping as a markdown table.
Never edit generated files by hand: change the rules file and rerun this script.
"""
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
RULES = ROOT / "rules" / "silver_transactions.yaml"
OUT = ROOT / "pipelines" / "silver" / "silver_transactions.sql"
DQX_OUT = ROOT / "rules" / "generated" / "silver_transactions.dqx.yml"
MAP_OUT = ROOT / "docs" / "generated" / "rule_cde_mapping.md"

REQUIRED = ["id", "name", "cde", "dimension", "criticality", "expression", "on_fail", "finding", "rationale"]
CRITICALITY = {"error", "warn"}
DIMENSIONS = {"completeness", "validity", "accuracy", "consistency", "uniqueness", "timeliness"}


def validate(doc):
    problems = []
    rules = doc.get("rules") or []
    if not rules:
        problems.append("no rules found")
    seen_ids, seen_outcomes = set(), set()
    for i, r in enumerate(rules, 1):
        where = r.get("id", f"rule #{i}")
        for f in REQUIRED:
            if r.get(f) in (None, ""):
                problems.append(f"{where}: missing {f}")
        if r.get("criticality") not in CRITICALITY:
            problems.append(f"{where}: criticality must be one of {sorted(CRITICALITY)}")
        if r.get("dimension") not in DIMENSIONS:
            problems.append(f"{where}: dimension must be one of {sorted(DIMENSIONS)}")
        if r.get("id") in seen_ids:
            problems.append(f"{where}: duplicate id")
        if r.get("on_fail") in seen_outcomes:
            problems.append(f"{where}: duplicate on_fail {r.get('on_fail')}")
        seen_ids.add(r.get("id"))
        seen_outcomes.add(r.get("on_fail"))
    return problems


def sql_str(s):
    return "'" + str(s).replace("\\", "\\\\").replace("'", "\\'") + "'"


def one_line(expr):
    return " ".join(str(expr).split())


def generate(doc):
    rules = doc["rules"]
    errors = [r for r in rules if r["criticality"] == "error"]
    warns = [r for r in rules if r["criticality"] == "warn"]

    # A rule passes only when its expression is TRUE. NULL counts as a failure (coalesce to false),
    # so a rule can never pass by accident on a missing value.
    def passes(r):
        return f"coalesce(({one_line(r['expression'])}), false)"

    expectations = ",\n".join(
        f"  CONSTRAINT {r['id'].lower()}_{r['name']} EXPECT ({passes(r)})" for r in rules
    )
    reasons = ",\n".join(
        f"      CASE WHEN NOT {passes(r)} THEN {sql_str(r['on_fail'])} END" for r in errors
    )
    flags = ",\n".join(f"    NOT {passes(r)} AS {r['on_fail']}" for r in warns)
    flag_cols = "".join(f",\n  {r['on_fail']}" for r in warns)
    index = "\n".join(
        f"--   {r['id']}  {r['criticality']:<5}  {r['on_fail']:<22} {r['dimension']:<12} {r['finding']}" for r in rules
    )

    return f"""-- pipelines/silver/silver_transactions.sql
-- GENERATED from rules/silver_transactions.yaml by pgms/generate_silver_pipeline.py. Do not edit by hand.
-- Lakeflow declarative pipeline: Bronze -> staged (typed, classified) -> checked -> Silver or quarantine.
-- Pipeline settings: serverless; default catalog retail, default schema silver.
-- Run as an identity in pii_readers and retail_all_regions (docs/data_protection.md).
-- Before each run: refresh the customer key map (sql/16, step 3).
--
-- Rules ({len(rules)}: {len(errors)} error -> quarantine reason, {len(warns)} warn -> flag column)
{index}

-- 1. Staged: types, keys and classifications. Nothing is filtered here.
CREATE TEMPORARY VIEW transactions_staged AS
WITH src AS (
  SELECT
    invoice,
    upper(trim(stock_code))                                          AS stock_code,
    nullif(trim(description), '')                                    AS description,
    quantity                                                         AS quantity_raw,
    try_cast(quantity AS INT)                                        AS quantity,
    price                                                            AS price_raw,
    try_cast(price AS DECIMAL(12,4))                                 AS price,
    invoice_date                                                     AS invoice_date_raw,
    try_to_timestamp(invoice_date, 'yyyy-MM-dd HH:mm:ss')            AS invoice_ts,
    customer_id,
    country,
    _source_file                                                     AS source_file,
    ROW_NUMBER() OVER (PARTITION BY _source_file, invoice, stock_code, description, quantity,
                                    invoice_date, price, customer_id, country
                       ORDER BY _source_file)                        AS copy_number
  FROM retail.bronze.transactions
),
typed AS (
  SELECT s.*,
         CASE WHEN invoice RLIKE '^C' THEN 'cancellation'
              WHEN invoice RLIKE '^A' THEN 'bad_debt'
              WHEN invoice RLIKE '^[0-9]' THEN 'sale'
              ELSE 'unknown' END                                     AS invoice_type,
         to_date(invoice_ts)                                         AS business_date,
         CAST(quantity * price AS DECIMAL(18,4))                     AS line_value
  FROM src s
)
SELECT t.*,
       coalesce(rs.line_type,
                CASE WHEN t.stock_code RLIKE '^[0-9]{{5}}[A-Z]{{0,2}}$' THEN 'product' END) AS line_type,
       (t.invoice_type = 'sale' AND t.price = 0 AND t.customer_id IS NULL) AS is_stock_movement,
       CASE WHEN t.invoice_type = 'sale' AND t.price = 0 AND t.customer_id IS NULL
            THEN CASE WHEN t.quantity < 0 THEN 'out' WHEN t.quantity > 0 THEN 'in' END END AS stock_direction,
       t.customer_id IS NOT NULL                                     AS has_customer,
       ck.customer_key,
       rc.country_code,
       rc.code_type                                                  AS country_code_type,
       rc.is_domestic,
       cal.is_trading_day,
       rw.reason_code                                                AS movement_reason_lookup
FROM typed t
LEFT JOIN retail.silver.ref_stock_code       rs  ON rs.stock_code     = t.stock_code
LEFT JOIN retail.silver.ref_country          rc  ON rc.source_country = t.country
LEFT JOIN retail.silver.ref_trading_calendar cal ON cal.business_date = t.business_date
LEFT JOIN retail.silver.ref_stock_movement_reason rw ON rw.reason_text = lower(t.description)
LEFT JOIN retail.governance.customer_key_map ck  ON ck.customer_id    = t.customer_id;

-- 2. Checked: every rule as an expectation (pass and fail counts go to the event log),
--    error rules collected into quarantine_reasons, warn rules as flag columns.
CREATE TEMPORARY VIEW transactions_checked (
{expectations}
) AS
SELECT s.*,
       filter(array(
{reasons}
       ), x -> x IS NOT NULL)                                        AS quarantine_reasons,
{flags},
       CASE WHEN s.is_stock_movement
            THEN coalesce(s.movement_reason_lookup,
                          CASE WHEN s.description IS NULL THEN 'not_given' ELSE 'unmapped' END)
       END                                                           AS movement_reason_code
FROM transactions_staged s;

-- 3. Silver: rows that passed every error rule. No raw customer ID (customer_key only).
CREATE OR REFRESH MATERIALIZED VIEW retail.silver.transactions
COMMENT 'Typed, classified transaction lines that passed every error rule in rules/silver_transactions.yaml. Grain: one row per source line, duplicates removed. Customer identified by surrogate customer_key only (D010). Owner retail_data_owners; steward retail_data_stewards'
AS SELECT
  invoice,
  invoice_type,
  stock_code,
  line_type,
  description,
  quantity,
  price,
  line_value,
  invoice_ts,
  business_date,
  customer_key,
  has_customer,
  country,
  country_code,
  is_domestic,
  is_stock_movement,
  stock_direction,
  movement_reason_code{flag_cols},
  source_file
FROM transactions_checked
WHERE size(quarantine_reasons) = 0;

-- 4. Quarantine: rows that failed at least one error rule, with every reason. Raw values kept for
--    investigation, except the customer ID: customer_key only, as in Silver.
CREATE OR REFRESH MATERIALIZED VIEW retail.dq.transactions_quarantine
COMMENT 'Bronze lines that failed at least one error rule in rules/silver_transactions.yaml, with all reasons. Investigate, fix at source or in reference data, never edit here. Owner retail_data_stewards'
AS SELECT
  quarantine_reasons,
  quarantine_reasons[0]  AS primary_reason,
  invoice,
  stock_code,
  description,
  quantity_raw,
  price_raw,
  invoice_date_raw,
  customer_key,
  has_customer,
  country,
  invoice_type,
  line_type,
  copy_number,
  source_file
FROM transactions_checked
WHERE size(quarantine_reasons) > 0;
"""


def generate_dqx(doc):
    """The row rules as DQX checks. Same pass condition as the pipeline: NULL counts as a failure."""
    checks = []
    for r in doc["rules"]:
        checks.append({
            "name": r["on_fail"],
            "criticality": r["criticality"],
            "check": {
                "function": "sql_expression",
                "arguments": {
                    "expression": f"coalesce(({one_line(r['expression'])}), false)",
                    "msg": r["on_fail"],
                },
            },
            "user_metadata": {
                "rule_id": r["id"],
                "rule_name": r["name"],
                "cde": str(r["cde"]),
                "dimension": r["dimension"],
                "finding": str(r["finding"]),
            },
        })
    header = ("# Generated by pgms/generate_silver_pipeline.py from rules/silver_transactions.yaml. Do not edit.\n"
              "# DQX checks for the Silver staging row; names match the pipeline quarantine reasons.\n")
    return header + yaml.safe_dump(checks, sort_keys=False, allow_unicode=True, width=200)


def generate_mapping(doc):
    lines = [
        "# Rule-to-CDE mapping",
        "",
        "Generated by `pgms/generate_silver_pipeline.py` from `rules/silver_transactions.yaml`. Do not edit.",
        "",
        f"Dataset `{doc.get('dataset')}`; owner {doc.get('owner')}; steward {doc.get('steward')}; rules last reviewed {doc.get('last_reviewed')}.",
        "",
        "| Rule | Name | CDE | Dimension | Criticality | Outcome | Finding |",
        "| --- | --- | --- | --- | --- | --- | --- |",
    ]
    for r in sorted(doc["rules"], key=lambda r: (str(r["cde"]), r["id"])):
        lines.append(f"| {r['id']} | {r['name']} | {r['cde']} | {r['dimension']} | {r['criticality']} | "
                     f"`{r['on_fail']}` | {r['finding']} |")
    lines += ["", "## Coverage by CDE", "", "| CDE | Rules | Error | Warn |", "| --- | --- | --- | --- |"]
    by = {}
    for r in doc["rules"]:
        c = by.setdefault(str(r["cde"]), [0, 0, 0])
        c[0] += 1
        c[1 if r["criticality"] == "error" else 2] += 1
    for cde in sorted(by):
        n, e, w = by[cde]
        lines.append(f"| {cde} | {n} | {e} | {w} |")
    lines += ["", "## Table checks", "", "| Check | Name | Dimension | Condition |", "| --- | --- | --- | --- |"]
    for t in doc.get("dataset_checks") or []:
        lines.append(f"| {t['id']} | {t['name']} | {t['dimension']} | `{t['expression']}` |")
    return "\n".join(lines) + "\n"


def main():
    doc = yaml.safe_load(RULES.read_text(encoding="utf-8"))
    problems = validate(doc)
    if problems:
        print("Rules file has problems; nothing generated:")
        for p in problems:
            print("  -", p)
        sys.exit(1)
    outputs = [(OUT, generate(doc)), (DQX_OUT, generate_dqx(doc)), (MAP_OUT, generate_mapping(doc))]
    for path, text in outputs:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8", newline="\n")
    n = len(doc["rules"])
    print(f"OK: {n} rules validated; wrote " + ", ".join(str(p.relative_to(ROOT)) for p, _ in outputs))


if __name__ == "__main__":
    main()
