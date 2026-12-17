# Databricks notebook source
# /// script
# [tool.databricks.environment]
# environment_version = "6"
# ///
# MAGIC %md
# MAGIC # Gate checks (task 2 of the job `silver_gold_gate`)
# MAGIC Table checks T01 to T04 from `rules/silver_transactions.yaml`, after the Silver build:
# MAGIC rows conserve, value reconciles, quarantine rate within the threshold for the table (T03) and for every
# MAGIC business date (T04, added 13 Dec after INC-002: a bad day hid inside the table-wide rate).
# MAGIC Writes one row of evidence to `retail.dq.gate_results` and hands `gate_pass` to the condition task.
# MAGIC Runs as the job's run-as identity, which must be in pii_readers and retail_all_regions (as the pipelines).

# COMMAND ----------

spark.conf.set("spark.sql.session.timeZone", "UTC")  # D034: dates never depend on who runs this
# 1. Parameters: passed by the job; defaults let the notebook run on its own for testing
dbutils.widgets.text("job_run_id", "manual")
dbutils.widgets.text("threshold", "0.05")
dbutils.widgets.text("day_threshold", "0.15")
job_run_id = dbutils.widgets.get("job_run_id")
threshold = float(dbutils.widgets.get("threshold"))
day_threshold = float(dbutils.widgets.get("day_threshold"))
print("run:", job_run_id, " threshold:", threshold, " day_threshold:", day_threshold)

# COMMAND ----------

# 2. The three table checks, in one query (same definitions as sql/17 E1 to E3)
r = spark.sql("""
SELECT b.n AS bronze_rows, s.n AS silver_rows, q.n AS quarantine_rows,
       b.n - s.n - q.n                     AS unaccounted_rows,
       b.v - s.v - q.v                     AS value_difference,
       q.n / b.n                           AS quarantine_rate
FROM (SELECT COUNT(*) AS n,
             SUM(try_cast(quantity AS INT) * try_cast(price AS DECIMAL(12,4))) AS v
      FROM retail.bronze.transactions) b,
     (SELECT COUNT(*) AS n, SUM(line_value) AS v FROM retail.silver.transactions) s,
     (SELECT COUNT(*) AS n,
             SUM(try_cast(quantity_raw AS INT) * try_cast(price_raw AS DECIMAL(12,4))) AS v
      FROM retail.dq.transactions_quarantine) q
""").first()

# T04: the worst business date, quarantined share of its Bronze lines, excluding source_overlap (by design, D022)
d = spark.sql("""
SELECT b.d AS worst_day, coalesce(q.n, 0) / b.n AS worst_day_rate,
       COUNT_IF(coalesce(q.n, 0) / b.n > %s) OVER () AS days_over
FROM (SELECT substring(invoice_date, 1, 10) AS d, COUNT(*) AS n FROM retail.bronze.transactions GROUP BY 1) b
LEFT JOIN (SELECT substring(invoice_date_raw, 1, 10) AS d, COUNT(*) AS n
           FROM retail.dq.transactions_quarantine
           WHERE NOT array_contains(quarantine_reasons, 'source_overlap') GROUP BY 1) q USING (d)
ORDER BY worst_day_rate DESC LIMIT 1
""" % day_threshold).first()

t01 = r.unaccounted_rows == 0
t02 = r.value_difference == 0
t03 = float(r.quarantine_rate) <= threshold
t04 = float(d.worst_day_rate) <= day_threshold
gate_pass = t01 and t02 and t03 and t04
print(r.asDict())
print("worst day:", d.worst_day, "rate:", round(float(d.worst_day_rate), 4), "days over", day_threshold, ":", d.days_over)
print("T01", t01, " T02", t02, " T03", t03, " T04", t04, " -> gate_pass", gate_pass)

# COMMAND ----------

# 3. Evidence: one row per run, pass or fail
from pyspark.sql import functions as F
row = spark.createDataFrame([(job_run_id, r.bronze_rows, r.silver_rows, r.quarantine_rows, r.unaccounted_rows,
                              r.value_difference, float(r.quarantine_rate), threshold, t01, t02, t03, gate_pass,
                              d.worst_day, float(d.worst_day_rate), day_threshold, t04)],
    "job_run_id string, bronze_rows long, silver_rows long, quarantine_rows long, unaccounted_rows long, "
    "value_difference decimal(22,4), quarantine_rate double, threshold double, "
    "t01_pass boolean, t02_pass boolean, t03_pass boolean, gate_pass boolean, "
    "worst_day string, worst_day_rate double, day_threshold double, t04_pass boolean")
(row.withColumn("checked_at", F.current_timestamp())
    .withColumn("quarantine_rate", F.col("quarantine_rate").cast("decimal(9,6)"))
    .withColumn("threshold", F.col("threshold").cast("decimal(9,6)"))
    .withColumn("worst_day", F.col("worst_day").cast("date"))
    .withColumn("worst_day_rate", F.col("worst_day_rate").cast("decimal(9,6)"))
    .withColumn("day_threshold", F.col("day_threshold").cast("decimal(9,6)"))
    .select("job_run_id", "checked_at", "bronze_rows", "silver_rows", "quarantine_rows", "unaccounted_rows",
            "value_difference", "quarantine_rate", "threshold", "t01_pass", "t02_pass", "t03_pass", "gate_pass",
            "worst_day", "worst_day_rate", "day_threshold", "t04_pass")
    .write.mode("append").saveAsTable("retail.dq.gate_results"))

# COMMAND ----------

# 4. Hand the decision to the condition task. Outside a job the call is accepted but goes nowhere.
dbutils.jobs.taskValues.set(key="gate_pass", value="true" if gate_pass else "false")
print("task value gate_pass =", "true" if gate_pass else "false")