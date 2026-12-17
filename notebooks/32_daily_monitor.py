# Databricks notebook source
# /// script
# [tool.databricks.environment]
# environment_version = "6"
# ///
# MAGIC %md
# MAGIC # Daily monitor for the streaming Bronze feed (plan, 11 Dec), version 2.1
# MAGIC Checks one business date in `retail.bronze.transactions_stream` and appends one row per check to
# MAGIC `retail.dq.monitor_results`, and a numeric profile to `retail.dq.monitor_profile` (append only, sql/27).
# MAGIC Every row carries `monitor_version`, so a change to a check or threshold is itself evidence.
# MAGIC
# MAGIC | Check | Rule |
# MAGIC | --- | --- |
# MAGIC | freshness | a trading day must have data; a closed day must not (trading calendar, D018) |
# MAGIC | file_layout | the day's file header has exactly the expected 8 columns (catches a dropped column) |
# MAGIC | rescued_rows | any rows in `_rescued_data`: the source changed its layout (F043) |
# MAGIC | duplicate_file | more than one file for the date, or a file with the same content as another (v2.1, after INC-001) |
# MAGIC | column_completeness | a column that is normally full arrives empty (customer_id excluded: optional by design, D007; its mix is psi_customer_present) |
# MAGIC | volume_rows, volume_sales | against the median of the last 4 same weekdays, adjusted by last year's seasonal rise for the same week; ±30% warn, ±50% alert. Sales = net sales as D024 defines them (product sales + returns + discounts) |
# MAGIC | outlier_share | share of lines outside the trailing 90 days' mean ± 3 sd for quantity or price (D030); warn above twice the usual |
# MAGIC | psi_country, psi_invoice_type, psi_customer_present | mix **by invoice**, against the same weekday over the previous 8 weeks |
# MAGIC | psi_quantity, psi_price | distribution by line, against the previous 28 days, in the baseline's deciles |
# MAGIC
# MAGIC PSI under 0.10 pass, 0.10 to 0.25 warn, over 0.25 alert. Version 2 changes (13 Dec) are explained in D032.
# MAGIC Interactive: set `CHECK_DATE` below. In a job: parameters `through_date` (the date checked) and `job_run_id`.
# MAGIC Run as yourself (pii_readers, retail_all_regions): the row filter must not cut the counts.

# COMMAND ----------

spark.conf.set("spark.sql.session.timeZone", "UTC")  # D034: dates never depend on who runs this
# 1. Which date, which run
import re, math
from datetime import datetime, timezone

MONITOR_VERSION = "v2.1"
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
print("check_date:", check_date, " run_id:", run_id, " version:", MONITOR_VERSION)

# COMMAND ----------

# 2. Typed lines and one row per business date.
#    Line type as the Silver pipeline assigns it (reference table, else the product code pattern, D020).
#    Net sales as D024: product lines on sale and cancellation invoices plus discount lines.
spark.sql("""
  CREATE OR REPLACE TEMPORARY VIEW lines AS
  SELECT CAST(substring(t.invoice_date, 1, 10) AS DATE)                      AS business_date,
         t.invoice, t.country, t.customer_id, t._rescued_data,
         try_cast(t.quantity AS INT)                                         AS q,
         try_cast(t.price AS DECIMAL(12,4))                                  AS p,
         coalesce(rs.line_type,
                  CASE WHEN upper(trim(t.stock_code)) RLIKE '^[0-9]{5}[A-Z]{0,2}$' THEN 'product' END) AS line_type
  FROM retail.bronze.transactions_stream t
  LEFT JOIN retail.silver.ref_stock_code rs ON rs.stock_code = upper(trim(t.stock_code))""")

spark.sql("""
  CREATE OR REPLACE TEMPORARY VIEW daily AS
  SELECT business_date,
         COUNT(*)                                                             AS line_rows,
         SUM(CASE WHEN invoice RLIKE '^C?[0-9]' AND line_type IN ('product', 'discount') AND p > 0
                  THEN q * p END)                                             AS net_sales,
         COUNT(_rescued_data)                                                 AS rescued_rows
  FROM lines GROUP BY business_date""")

cal = spark.sql(f"""SELECT business_date, is_trading_day, non_trading_reason
                    FROM retail.silver.ref_trading_calendar WHERE business_date = DATE'{check_date}'""").collect()
assert cal, f"{check_date} is not in the trading calendar"
is_trading = cal[0]["is_trading_day"]
today = spark.sql(f"SELECT * FROM daily WHERE business_date = DATE'{check_date}'").collect()
today = today[0] if today else None
has_data = today is not None
print("trading day:", is_trading, "| data:", today)

results = []
def add(check, value, baseline, lower, upper, status, detail):
    results.append((run_id, checked_at, check_date, check, value, baseline, lower, upper, status, detail))

# COMMAND ----------

# 3. Freshness and rescued data
if is_trading and has_data:
    add("freshness", 1, 1, 1, 1, "pass", "Trading day; data received")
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

# 3d. Duplicate files (added v2.1 after INC-001): Auto Loader loads a file once by name, not by content.
#     Alert if a business date has more than one file, or if any file for the date has the same content signature
#     (row count and an order-independent hash of every row) as another file in the stream.
#     The hashes are summed as DECIMAL(38,0): a sum of a million 64-bit hashes overflows BIGINT, and ANSI mode raises an error.
sig = spark.sql("""
  SELECT _source_file,
         COUNT(*) AS n,
         SUM(CAST(xxhash64(invoice, stock_code, description, quantity, invoice_date, price, customer_id, country) AS DECIMAL(38,0))) AS h
  FROM retail.bronze.transactions_stream GROUP BY _source_file""")
sig.createOrReplaceTempView("file_signatures")
today_files = [r["_source_file"] for r in spark.sql(f"""
  SELECT DISTINCT _source_file FROM retail.bronze.transactions_stream
  WHERE substring(invoice_date, 1, 10) = '{check_date}'""").collect()]
twins = spark.sql(f"""
  SELECT a._source_file AS file, b._source_file AS same_as
  FROM file_signatures a JOIN file_signatures b
    ON a.n = b.n AND a.h = b.h AND a._source_file < b._source_file
  WHERE a._source_file IN ({", ".join("'" + f.replace("'", "''") + "'" for f in today_files) or "''"})
     OR b._source_file IN ({", ".join("'" + f.replace("'", "''") + "'" for f in today_files) or "''"})""").collect()
if not has_data:
    add("duplicate_file", 0, 1, 0, 1, "pass", "No data for the check date")
elif len(today_files) > 1 or twins:
    pairs = "; ".join(f"{t['file']} = {t['same_as']}" for t in twins) or "none identical"
    add("duplicate_file", len(today_files), 1, 1, 1, "alert",
        f"{len(today_files)} files for this date: {', '.join(sorted(today_files))}. Identical content: {pairs}")
else:
    add("duplicate_file", 1, 1, 1, 1, "pass", f"One file for this date ({today_files[0]}); no other file has the same content")

# COMMAND ----------

# 3c. Column completeness: a column that is normally full arrives empty.
#     customer_id is excluded: it is optional by design (D007) and its mix is checked by psi_customer_present.
COLS = ["invoice", "stock_code", "description", "quantity", "invoice_date", "price", "country"]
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

# 4. Volume: median of the last 4 same weekdays, adjusted for the season with last year's rise for the same week.
#    seasonal factor = (same weekday 52 weeks ago) / (median of the 4 same weekdays before it); 1.0 if last year is missing.
#    Expected = median x factor. Within ±30% pass, ±30 to 50% warn, beyond ±50% alert.
def same_weekday_median(metric, anchor_sql):
    r = spark.sql(f"""
      SELECT percentile_approx(v, 0.5) AS med, COUNT(*) AS n FROM (
        SELECT d.{metric} AS v FROM daily d
        JOIN retail.silver.ref_trading_calendar c ON c.business_date = d.business_date AND c.is_trading_day
        WHERE d.business_date < {anchor_sql} AND dayofweek(d.business_date) = dayofweek({anchor_sql})
        ORDER BY d.business_date DESC LIMIT 4)""").collect()[0]
    return (float(r["med"]) if r["med"] is not None else None), r["n"]

def value_on(metric, date_sql):
    r = spark.sql(f"SELECT {metric} AS v FROM daily WHERE business_date = {date_sql}").collect()
    return float(r[0]["v"]) if r and r[0]["v"] is not None else None

def judge(check, metric, label):
    if not is_trading:
        add(check, value_on(metric, f"DATE'{check_date}'") or 0, None, None, None, "pass", "Closed day: no volume check")
        return
    value = value_on(metric, f"DATE'{check_date}'") or 0.0
    med, n = same_weekday_median(metric, f"DATE'{check_date}'")
    if med is None or n < 3:
        add(check, value, med, None, None, "warn", f"Only {n} comparable days: baseline too thin")
        return
    ly_date = f"date_sub(DATE'{check_date}', 364)"
    ly_value = value_on(metric, ly_date)
    ly_med, ly_n = same_weekday_median(metric, ly_date)
    factor = ly_value / ly_med if (ly_value and ly_med and ly_n >= 3) else 1.0
    expected = med * factor
    lo, hi = expected * 0.5, expected * 1.5
    dev = value / expected - 1 if expected else 0
    status = "pass" if abs(dev) <= 0.30 else ("warn" if abs(dev) <= 0.50 else "alert")
    add(check, value, expected, lo, hi, status,
        f"{label} {value:,.0f} vs {expected:,.0f} expected ({dev:+.0%}): median of last {n} same weekdays "
        f"{med:,.0f} x seasonal factor {factor:.2f} from the same week last year")

judge("volume_rows", "line_rows", "Lines")
judge("volume_sales", "net_sales", "Net sales")

# COMMAND ----------

# 5. Outlier share: lines whose quantity or price is outside the trailing 90 days' mean ± 3 standard deviations
out = spark.sql(f"""
  WITH ref AS (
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

# 5b. Daily numeric profile, stored for trends and the dashboard, not alerted on (one big order moves mean and max)
NUMERIC = {"quantity": "q", "price": "p", "line_value": "q * p"}
profile_rows = []
if has_data:
    for col, expr in NUMERIC.items():
        r = spark.sql(f"""
          SELECT MIN(v) AS min, percentile_approx(v, 0.05) AS p05, percentile_approx(v, 0.5) AS median,
                 AVG(v) AS mean, percentile_approx(v, 0.95) AS p95, MAX(v) AS max,
                 AVG(CASE WHEN v IS NULL THEN 1.0 ELSE 0.0 END) AS empty_share, COUNT(*) AS lines
          FROM (SELECT {expr} AS v FROM lines WHERE business_date = DATE'{check_date}')""").collect()[0]
        for stat in ("min", "p05", "median", "mean", "p95", "max", "empty_share", "lines"):
            profile_rows.append((run_id, checked_at, check_date, col, stat,
                                 None if r[stat] is None else float(r[stat]), MONITOR_VERSION))
    (spark.createDataFrame(profile_rows, "run_id STRING, checked_at TIMESTAMP, check_date STRING, column_name STRING, "
                                         "stat_name STRING, stat_value DOUBLE, monitor_version STRING")
          .selectExpr("run_id", "checked_at", "CAST(check_date AS DATE) AS check_date", "column_name", "stat_name",
                      "CAST(stat_value AS DECIMAL(22,4)) AS stat_value", "monitor_version")
          .write.mode("append").saveAsTable("retail.dq.monitor_profile"))
print("profile rows written:", len(profile_rows))

# COMMAND ----------

# 5c. Distribution shift (PSI). PSI = sum over buckets of (today% - baseline%) x ln(today% / baseline%).
#     Mix checks count invoices (one large order no longer swings the day) against the same weekday over 8 weeks;
#     quantity and price count lines against the previous 28 days, in the baseline's deciles.
SAME_WEEKDAY = f"""business_date BETWEEN date_sub(DATE'{check_date}', 56) AND DATE'{check_date}'
                   AND dayofweek(business_date) = dayofweek(DATE'{check_date}')"""
LAST_28 = f"business_date BETWEEN date_sub(DATE'{check_date}', 28) AND DATE'{check_date}'"
PERIOD = f"CASE WHEN business_date = DATE'{check_date}' THEN 'today' ELSE 'base' END"

spark.sql("""
  CREATE OR REPLACE TEMPORARY VIEW invoices AS
  SELECT business_date, invoice,
         MAX(country) AS country,
         MAX(CASE WHEN nullif(trim(customer_id), '') IS NULL THEN 0 ELSE 1 END) AS has_customer
  FROM lines GROUP BY business_date, invoice""")

top_countries = [r["country"] for r in spark.sql(f"""
  SELECT country FROM invoices WHERE {SAME_WEEKDAY} AND business_date < DATE'{check_date}'
  GROUP BY country ORDER BY COUNT(*) DESC LIMIT 5""").collect() if r["country"] is not None]
country_list = ", ".join("'" + c.replace("'", "''") + "'" for c in top_countries) or "''"

def decile_bucket(expr):
    cuts = spark.sql(f"""
      SELECT percentile_approx({expr}, array(0.1,0.2,0.3,0.4,0.5,0.6,0.7,0.8,0.9)) AS c
      FROM lines WHERE {LAST_28} AND business_date < DATE'{check_date}'""").collect()[0]["c"]
    cuts = sorted(set(float(x) for x in cuts if x is not None))
    whens = " ".join(f"WHEN {expr} <= {c} THEN 'b{i:02d}'" for i, c in enumerate(cuts))
    return f"CASE WHEN {expr} IS NULL THEN 'empty' {whens} ELSE 'b{len(cuts):02d}' END"

PSI_CHECKS = {
    "psi_country":          ("invoices", SAME_WEEKDAY, f"CASE WHEN country IN ({country_list}) THEN country ELSE 'other' END", "invoices"),
    "psi_invoice_type":     ("invoices", SAME_WEEKDAY, "CASE WHEN invoice RLIKE '^C' THEN 'cancellation' WHEN invoice RLIKE '^A' THEN 'bad_debt' "
                                                       "WHEN invoice RLIKE '^[0-9]' THEN 'sale' ELSE 'unknown' END", "invoices"),
    "psi_customer_present": ("invoices", SAME_WEEKDAY, "CASE WHEN has_customer = 1 THEN 'yes' ELSE 'no' END", "invoices"),
    "psi_quantity":         ("lines", LAST_28, decile_bucket("q"), "lines"),
    "psi_price":            ("lines", LAST_28, decile_bucket("p"), "lines"),
}

for check, (source, window, bucket, unit) in PSI_CHECKS.items():
    if not has_data:
        add(check, None, None, None, None, "pass", "No data for the check date")
        continue
    mix = spark.sql(f"SELECT {PERIOD} AS period, {bucket} AS bucket, COUNT(*) AS n FROM {source} WHERE {window} GROUP BY 1, 2").collect()
    totals, counts = {"today": 0, "base": 0}, {}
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
        f"PSI {psi:.3f} on {totals['today']:,} {unit}; biggest shift in '{top}': {t_share:.1%} today vs {b_share:.1%} in the baseline")

# COMMAND ----------

# 6. Append the evidence and show it
schema = ("run_id STRING, checked_at TIMESTAMP, check_date STRING, check_name STRING, metric_value DOUBLE, "
          "baseline DOUBLE, lower_bound DOUBLE, upper_bound DOUBLE, status STRING, detail STRING")
rows = spark.createDataFrame([tuple(None if v is None else (float(v) if i in (4, 5, 6, 7) else v)
                                    for i, v in enumerate(r)) for r in results], schema)
(rows.selectExpr("run_id", "checked_at", "CAST(check_date AS DATE) AS check_date", "check_name",
                 "CAST(metric_value AS DECIMAL(22,4)) AS metric_value", "CAST(baseline AS DECIMAL(22,4)) AS baseline",
                 "CAST(lower_bound AS DECIMAL(22,4)) AS lower_bound", "CAST(upper_bound AS DECIMAL(22,4)) AS upper_bound",
                 "status", "detail", f"'{MONITOR_VERSION}' AS monitor_version")
     .write.mode("append").saveAsTable("retail.dq.monitor_results"))
display(rows.select("check_date", "check_name", "metric_value", "baseline", "status", "detail"))

# Hand the worst status to a job (alert > warn > pass); outside a job this is accepted and goes nowhere
worst = "alert" if any(r[8] == "alert" for r in results) else ("warn" if any(r[8] == "warn" for r in results) else "pass")
dbutils.jobs.taskValues.set(key="monitor_status", value=worst)
print("worst status:", worst)