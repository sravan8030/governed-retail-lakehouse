# Databricks notebook source
# /// script
# [tool.databricks.environment]
# environment_version = "6"
# ///
# MAGIC %md
# MAGIC # Daily monitor for the streaming Bronze feed (plan, 11 Dec)
# MAGIC Checks one business date in `retail.bronze.transactions_stream` and appends one row per check to
# MAGIC `retail.dq.monitor_results` (append only, sql/27):
# MAGIC - **freshness**: a trading day must have a file; a closed day must not (trading calendar, D018)
# MAGIC - **file_layout**: the day's file header must have exactly the expected 8 columns (catches a dropped column,
# MAGIC   which rescue cannot see)
# MAGIC - **rescued_rows**: rows that landed in `_rescued_data` mean the source changed its layout (F043)
# MAGIC - **column_completeness**: each column's empty share against its own trailing share (catches a column sent empty)
# MAGIC - **volume_rows**, **volume_sales**: against the same weekday over the previous 8 trading weeks, so a quiet
# MAGIC   Sunday is not judged against a busy Thursday; outside mean ± 2 standard deviations warns, ± 3 alerts
# MAGIC - **outlier_share**: share of lines outside the trailing 90 days' mean ± 3 standard deviations for quantity or
# MAGIC   price (the profiler's ranges reused as a signal, D030); warns when more than twice the trailing average
# MAGIC - **psi_country, psi_invoice_type, psi_customer_present, psi_quantity, psi_price**: distribution shift against the
# MAGIC   previous 28 days (PSI under 0.10 pass, 0.10 to 0.25 warn, over 0.25 alert); thresholds to be tuned from the replay
# MAGIC - **daily profile** of quantity, price and line value (min, p05, median, mean, p95, max, empty share) stored in
# MAGIC   `retail.dq.monitor_profile` for trends; not alerted on
# MAGIC
# MAGIC Interactive: set `CHECK_DATE` below. In a job: parameters `through_date` (the date checked) and `job_run_id`.
# MAGIC Run as yourself (pii_readers, retail_all_regions): the row filter must not cut the counts.

# COMMAND ----------

# 1. Which date, which run
import re
from datetime import datetime, timezone

CHECK_DATE = "2011-12-01"   # interactive runs

def job_parameter(name):
    """Value passed by a job task, or None when run interactively (no such widget)."""
    try:
        value = dbutils.widgets.get(name)
        return value or None
    except Exception:
        return None

check_date = job_parameter("through_date") or CHECK_DATE
run_id = job_parameter("job_run_id") or "manual"
assert re.fullmatch(r"\d{4}-\d{2}-\d{2}", check_date), check_date
checked_at = datetime.now(timezone.utc)
print("check_date:", check_date, " run_id:", run_id)

# COMMAND ----------

# 2. One row per business date in the stream: lines, sales value, rescued rows, file present
#    Sales = quantity x price on priced sale invoices, as received (a raw-feed monitor, not Gold's net sales).
daily = spark.sql("""
  SELECT CAST(substring(invoice_date, 1, 10) AS DATE)                              AS business_date,
         COUNT(*)                                                                    AS line_rows,
         SUM(CASE WHEN invoice RLIKE '^[0-9]' AND try_cast(price AS DECIMAL(12,4)) > 0
                  THEN try_cast(quantity AS INT) * try_cast(price AS DECIMAL(12,4)) END) AS sales_value,
         COUNT(_rescued_data)                                                        AS rescued_rows,
         COUNT(DISTINCT _source_file)                                                AS files
  FROM retail.bronze.transactions_stream
  GROUP BY 1""")
daily.createOrReplaceTempView("daily")

cal = spark.sql(f"""SELECT business_date, is_trading_day, non_trading_reason
                    FROM retail.silver.ref_trading_calendar WHERE business_date = DATE'{check_date}'""").collect()
assert cal, f"{check_date} is not in the trading calendar"
is_trading = cal[0]["is_trading_day"]
today = spark.sql(f"SELECT * FROM daily WHERE business_date = DATE'{check_date}'").collect()
today = today[0] if today else None
print("trading day:", is_trading, "| data:", today)

# COMMAND ----------

# 3. Freshness and rescued data
results = []
def add(check, value, baseline, lower, upper, status, detail):
    results.append((run_id, checked_at, check_date, check, value, baseline, lower, upper, status, detail))

has_data = today is not None
if is_trading and has_data:
    add("freshness", 1, 1, 1, 1, "pass", "Trading day; file received")
elif is_trading and not has_data:
    add("freshness", 0, 1, 1, 1, "alert", "Trading day with no data: file missing or late")
elif not is_trading and has_data:
    add("freshness", 1, 0, 0, 0, "alert", f"Data on a closed day ({cal[0]['non_trading_reason']}): calendar or dates wrong")
else:
    add("freshness", 0, 0, 0, 0, "pass", f"Closed day ({cal[0]['non_trading_reason']}); no data expected")

rescued = today["rescued_rows"] if has_data else 0
add("rescued_rows", rescued, 0, 0, 0, "alert" if rescued > 0 else "pass",
    f"{rescued} rows with rescued data: the source layout changed; raise to the data owner" if rescued
    else "No rescued data")

# COMMAND ----------

# 3b. File layout: compare the header of the day's file with the expected columns.
#     Rescue catches added and renamed columns; only this catches a dropped one.
EXPECTED = ["Invoice", "StockCode", "Description", "Quantity", "InvoiceDate", "Price", "Customer ID", "Country"]
FEED = "/Volumes/retail/bronze/landing/feed"
day_files = [f for f in dbutils.fs.ls(FEED) if f.name.endswith(".csv") and check_date in f.name]
if not day_files:
    add("file_layout", None, len(EXPECTED), len(EXPECTED), len(EXPECTED), "alert" if is_trading else "pass",
        "No file for this date" + (": see freshness" if is_trading else ""))
for f in day_files:
    header = [c.strip().strip('"') for c in dbutils.fs.head(f.path, 4096).splitlines()[0].split(",")]
    missing = [c for c in EXPECTED if c not in header]
    extra = [c for c in header if c not in EXPECTED]
    ok = not missing and not extra
    add("file_layout", len(header), len(EXPECTED), len(EXPECTED), len(EXPECTED), "pass" if ok else "alert",
        f"{f.name}: expected columns present" if ok
        else f"{f.name}: missing {missing or 'none'}; unexpected {extra or 'none'}")

# COMMAND ----------

# 3c. Column completeness: empty share per column against the same column over the previous 28 days.
#     A normally full column that arrives empty is an alert; customer_id is judged against its own ~23%.
COLS = ["invoice", "stock_code", "description", "quantity", "invoice_date", "price", "customer_id", "country"]
null_exprs = ", ".join(f"AVG(CASE WHEN nullif(trim({c}), '') IS NULL THEN 1.0 ELSE 0.0 END) AS {c}" for c in COLS)
shares = spark.sql(f"""
  SELECT CASE WHEN substring(invoice_date, 1, 10) = '{check_date}' THEN 'today' ELSE 'trailing' END AS period,
         {null_exprs}
  FROM retail.bronze.transactions_stream
  WHERE substring(invoice_date, 1, 10) BETWEEN CAST(date_sub(DATE'{check_date}', 28) AS STRING) AND '{check_date}'
  GROUP BY 1""").collect()
by_period = {r["period"]: r for r in shares}
if has_data and "today" in by_period and "trailing" in by_period:
    jumps = {c: float(by_period["today"][c]) - float(by_period["trailing"][c]) for c in COLS}
    worst_col = max(jumps, key=jumps.get)
    t, b = float(by_period["today"][worst_col]), float(by_period["trailing"][worst_col])
    jump = jumps[worst_col]
    status = "alert" if jump > 0.5 else ("warn" if jump > 0.1 else "pass")
    add("column_completeness", t, b, None, b + 0.1, status,
        f"Largest rise in empty values: {worst_col} {t:.1%} vs {b:.1%} usual" if jump > 0
        else "No column emptier than usual")
else:
    add("column_completeness", None, None, None, None, "pass", "No data for the check date")

# COMMAND ----------

# 4. Volume against the same weekday over the previous 8 trading weeks
base = spark.sql(f"""
  WITH same_weekday AS (
    SELECT d.* FROM daily d
    JOIN retail.silver.ref_trading_calendar c ON c.business_date = d.business_date AND c.is_trading_day
    WHERE d.business_date < DATE'{check_date}'
      AND dayofweek(d.business_date) = dayofweek(DATE'{check_date}')
    ORDER BY d.business_date DESC LIMIT 8)
  SELECT COUNT(*) AS n, AVG(line_rows) AS rows_mean, STDDEV(line_rows) AS rows_sd,
         AVG(sales_value) AS sales_mean, STDDEV(sales_value) AS sales_sd
  FROM same_weekday""").collect()[0]

def judge(check, value, mean, sd, label):
    if not is_trading:
        add(check, value, None, None, None, "pass", "Closed day: no volume check")
        return
    if base["n"] < 4 or mean is None or sd is None:
        add(check, value, mean, None, None, "warn", f"Only {base['n']} comparable days: baseline too thin")
        return
    lo2, hi2, lo3, hi3 = mean - 2 * sd, mean + 2 * sd, max(mean - 3 * sd, 0), mean + 3 * sd
    status = "pass" if lo2 <= value <= hi2 else ("warn" if lo3 <= value <= hi3 else "alert")
    pct = (value / mean - 1) * 100 if mean else 0
    add(check, value, mean, lo3, hi3, status,
        f"{label} {value:,.0f} vs {mean:,.0f} expected ({pct:+.0f}%), same weekday, last {base['n']} weeks")

judge("volume_rows", today["line_rows"] if has_data else 0, base["rows_mean"], base["rows_sd"], "Lines")
judge("volume_sales", float(today["sales_value"] or 0) if has_data else 0.0,
      float(base["sales_mean"]) if base["sales_mean"] is not None else None,
      float(base["sales_sd"]) if base["sales_sd"] is not None else None, "Sales")

# COMMAND ----------

# 5. Outlier share: lines whose quantity or price is outside the trailing 90 days' mean ± 3 standard deviations
out = spark.sql(f"""
  WITH lines AS (
    SELECT CAST(substring(invoice_date, 1, 10) AS DATE) AS business_date,
           try_cast(quantity AS INT) AS q, try_cast(price AS DECIMAL(12,4)) AS p
    FROM retail.bronze.transactions_stream),
  ref AS (
    SELECT AVG(q) qm, STDDEV(q) qs, AVG(p) pm, STDDEV(p) ps FROM lines
    WHERE business_date >= date_sub(DATE'{check_date}', 90) AND business_date < DATE'{check_date}'),
  flagged AS (
    SELECT l.business_date,
           CASE WHEN abs(l.q - r.qm) > 3 * r.qs OR abs(l.p - r.pm) > 3 * r.ps THEN 1 ELSE 0 END AS is_outlier
    FROM lines l CROSS JOIN ref r
    WHERE l.business_date >= date_sub(DATE'{check_date}', 90) AND l.business_date <= DATE'{check_date}'),
  by_day AS (SELECT business_date, AVG(is_outlier) AS share FROM flagged GROUP BY 1)
  SELECT MAX(CASE WHEN business_date = DATE'{check_date}' THEN share END) AS today_share,
         AVG(CASE WHEN business_date < DATE'{check_date}' THEN share END) AS trailing_share
  FROM by_day""").collect()[0]

if has_data and out["today_share"] is not None and out["trailing_share"]:
    share, trail = float(out["today_share"]), float(out["trailing_share"])
    add("outlier_share", share, trail, 0, 2 * trail, "warn" if share > 2 * trail else "pass",
        f"{share:.2%} of lines outside the 90-day range vs {trail:.2%} on average")
else:
    add("outlier_share", None, None, None, None, "pass", "No data for the check date")

# COMMAND ----------

# 5b. Daily numeric profile, stored for trends and the dashboard, not alerted on (one big order moves mean and max).
#     One row per date, column and statistic in retail.dq.monitor_profile (sql/27).
NUMERIC = {"quantity": "try_cast(quantity AS INT)",
           "price": "try_cast(price AS DECIMAL(12,4))",
           "line_value": "try_cast(quantity AS INT) * try_cast(price AS DECIMAL(12,4))"}
profile_rows = []
if has_data:
    for col, expr in NUMERIC.items():
        r = spark.sql(f"""
          SELECT MIN(v) AS min, percentile_approx(v, 0.05) AS p05, percentile_approx(v, 0.5) AS median,
                 AVG(v) AS mean, percentile_approx(v, 0.95) AS p95, MAX(v) AS max,
                 AVG(CASE WHEN v IS NULL THEN 1.0 ELSE 0.0 END) AS empty_share, COUNT(*) AS lines
          FROM (SELECT {expr} AS v FROM retail.bronze.transactions_stream
                WHERE substring(invoice_date, 1, 10) = '{check_date}')""").collect()[0]
        for stat in ("min", "p05", "median", "mean", "p95", "max", "empty_share", "lines"):
            profile_rows.append((run_id, checked_at, check_date, col, stat,
                                 None if r[stat] is None else float(r[stat])))
    (spark.createDataFrame(profile_rows, "run_id STRING, checked_at TIMESTAMP, check_date STRING, column_name STRING, "
                                         "stat_name STRING, stat_value DOUBLE")
          .selectExpr("run_id", "checked_at", "CAST(check_date AS DATE) AS check_date", "column_name", "stat_name",
                      "CAST(stat_value AS DECIMAL(22,4)) AS stat_value")
          .write.mode("append").saveAsTable("retail.dq.monitor_profile"))
print("profile rows written:", len(profile_rows))

# COMMAND ----------

# 5c. Distribution shift (PSI, Population Stability Index), today against the previous 28 days.
#     PSI = sum over buckets of (today% - baseline%) x ln(today% / baseline%). Under 0.10 stable, 0.10 to 0.25 warn,
#     over 0.25 alert: the usual scorecard-monitoring bands. Numeric columns use the baseline's deciles as buckets.
import math
WINDOW = f"""substring(invoice_date, 1, 10) BETWEEN CAST(date_sub(DATE'{check_date}', 28) AS STRING) AND '{check_date}'"""
PERIOD = f"""CASE WHEN substring(invoice_date, 1, 10) = '{check_date}' THEN 'today' ELSE 'base' END"""

top_countries = [r["country"] for r in spark.sql(f"""
  SELECT country FROM retail.bronze.transactions_stream
  WHERE {WINDOW} AND substring(invoice_date, 1, 10) < '{check_date}'
  GROUP BY country ORDER BY COUNT(*) DESC LIMIT 10""").collect()]
country_list = ", ".join("'" + c.replace("'", "''") + "'" for c in top_countries if c is not None)

DISCRETE = {
    "psi_country": f"CASE WHEN country IN ({country_list}) THEN country ELSE 'other' END",
    "psi_invoice_type": "CASE WHEN invoice RLIKE '^C' THEN 'cancellation' WHEN invoice RLIKE '^A' THEN 'bad_debt' "
                        "WHEN invoice RLIKE '^[0-9]' THEN 'sale' ELSE 'unknown' END",
    "psi_customer_present": "CASE WHEN nullif(trim(customer_id), '') IS NULL THEN 'no' ELSE 'yes' END",
}

def decile_bucket(expr):
    cuts = spark.sql(f"""
      SELECT percentile_approx({expr}, array(0.1,0.2,0.3,0.4,0.5,0.6,0.7,0.8,0.9)) AS c
      FROM retail.bronze.transactions_stream
      WHERE {WINDOW} AND substring(invoice_date, 1, 10) < '{check_date}'""").collect()[0]["c"]
    cuts = sorted(set(float(x) for x in cuts if x is not None))
    whens = " ".join(f"WHEN {expr} <= {c} THEN 'b{i:02d}'" for i, c in enumerate(cuts))
    return f"CASE WHEN {expr} IS NULL THEN 'empty' {whens} ELSE 'b{len(cuts):02d}' END"

BUCKETED = dict(DISCRETE)
BUCKETED["psi_quantity"] = decile_bucket(NUMERIC["quantity"])
BUCKETED["psi_price"] = decile_bucket(NUMERIC["price"])

for check, bucket in BUCKETED.items():
    if not has_data:
        add(check, None, None, None, None, "pass", "No data for the check date")
        continue
    mix = spark.sql(f"""
      SELECT {PERIOD} AS period, {bucket} AS bucket, COUNT(*) AS n
      FROM retail.bronze.transactions_stream WHERE {WINDOW} GROUP BY 1, 2""").collect()
    totals = {"today": 0, "base": 0}
    counts = {}
    for r in mix:
        totals[r["period"]] += r["n"]
        counts.setdefault(r["bucket"], {"today": 0, "base": 0})[r["period"]] = r["n"]
    eps = 1e-4
    contrib = {}
    for b, c in counts.items():
        a = max(c["today"] / totals["today"], eps) if totals["today"] else eps
        e = max(c["base"] / totals["base"], eps) if totals["base"] else eps
        contrib[b] = (a - e) * math.log(a / e)
    psi = sum(contrib.values())
    top = max(contrib, key=contrib.get)
    status = "pass" if psi < 0.10 else ("warn" if psi <= 0.25 else "alert")
    t_share = counts[top]["today"] / totals["today"] if totals["today"] else 0
    b_share = counts[top]["base"] / totals["base"] if totals["base"] else 0
    add(check, psi, 0, 0, 0.25, status,
        f"PSI {psi:.3f}; biggest shift in '{top}': {t_share:.1%} today vs {b_share:.1%} over the previous 28 days")

# COMMAND ----------

# 6. Append the evidence and show it
schema = ("run_id STRING, checked_at TIMESTAMP, check_date STRING, check_name STRING, metric_value DOUBLE, "
          "baseline DOUBLE, lower_bound DOUBLE, upper_bound DOUBLE, status STRING, detail STRING")
rows = spark.createDataFrame([tuple(None if v is None else (float(v) if i in (4, 5, 6, 7) else v)
                                    for i, v in enumerate(r)) for r in results], schema)
(rows.selectExpr("run_id", "checked_at", "CAST(check_date AS DATE) AS check_date", "check_name",
                 "CAST(metric_value AS DECIMAL(22,4)) AS metric_value", "CAST(baseline AS DECIMAL(22,4)) AS baseline",
                 "CAST(lower_bound AS DECIMAL(22,4)) AS lower_bound", "CAST(upper_bound AS DECIMAL(22,4)) AS upper_bound",
                 "status", "detail")
     .write.mode("append").saveAsTable("retail.dq.monitor_results"))
display(rows.select("check_date", "check_name", "metric_value", "baseline", "lower_bound", "upper_bound", "status", "detail"))

# Hand the worst status to a job (alert > warn > pass); outside a job this is accepted and goes nowhere
worst = "alert" if any(r[8] == "alert" for r in results) else ("warn" if any(r[8] == "warn" for r in results) else "pass")
dbutils.jobs.taskValues.set(key="monitor_status", value=worst)
print("worst status:", worst)