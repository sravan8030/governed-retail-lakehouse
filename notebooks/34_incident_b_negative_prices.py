# Databricks notebook source
# /// script
# [tool.databricks.environment]
# environment_version = "6"
# ///
# MAGIC %md
# MAGIC # Incident B (simulated): a day of negative prices on the batch path (plan, 14 Dec)
# MAGIC The source sends every priced line of Tuesday 15 Nov 2011 with a minus sign on the price. Silver's R08 quarantines
# MAGIC them (`negative_price`), but they are a small share of the whole table, so the hypothesis is that the gate's
# MAGIC quarantine rate (T03, whole table, 5%) still passes, Gold refreshes, and `daily_sales` silently loses the day.
# MAGIC
# MAGIC 1. Cell 1 (before-state). 2. Cell 2 (plant), note the time. 3. Run the job `silver_gold_gate`.
# MAGIC 4. Cell 3 (what the gate did, what Gold shows). Stop for triage. 5. Cell 4 (restore Bronze), rerun the job,
# MAGIC cell 5 (verify). Times go into the post-mortem in `docs/incidents.md`.
# MAGIC Run as yourself (pii_readers, retail_all_regions): the row filter and mask must not cut or blank rows.

# COMMAND ----------

# 1. Before-state: the day's lines, any already-negative prices (must be 0 for the restore to be exact), Gold's figures
from datetime import datetime, timezone
DAY = "2011-11-15"
display(spark.sql(f"""
  SELECT COUNT(*)                                                         AS bronze_lines,
         COUNT_IF(price LIKE '-%')                                        AS already_negative,
         COUNT_IF(try_cast(price AS DECIMAL(12,4)) > 0)                   AS priced_lines_to_flip,
         (SELECT COUNT(*) FROM retail.bronze.transactions)                AS bronze_total
  FROM retail.bronze.transactions WHERE substring(invoice_date, 1, 10) = '{DAY}'"""))
display(spark.sql(f"""
  SELECT business_date, SUM(net_sales) AS net_sales, SUM(fact_lines) AS fact_lines
  FROM retail.gold.daily_sales WHERE business_date = DATE'{DAY}' GROUP BY business_date"""))
display(spark.sql("SELECT * FROM retail.dq.gate_results ORDER BY checked_at DESC LIMIT 1"))

# COMMAND ----------

# 2. Plant: every priced line of the day arrives with a negative price. Price-0 lines (stock movements) are left alone.
#    Bronze has a row filter, so time travel is unavailable (F040): the restore in cell 4 reverses this exact change.
assert spark.sql(f"""SELECT COUNT_IF(price LIKE '-%') AS n FROM retail.bronze.transactions
                     WHERE substring(invoice_date, 1, 10) = '{DAY}'""").collect()[0]["n"] == 0, "day already has negative prices"
res = spark.sql(f"""
  UPDATE retail.bronze.transactions
  SET price = concat('-', price)
  WHERE substring(invoice_date, 1, 10) = '{DAY}' AND try_cast(price AS DECIMAL(12,4)) > 0""").collect()
print("planted at (UTC):", datetime.now(timezone.utc).isoformat(timespec="seconds"), "| rows changed:", res[0]["num_affected_rows"])
# Now run the job silver_gold_gate (Run now), then cell 3.

# COMMAND ----------

# 3. What the gate decided, what was quarantined, and what Gold now shows for the day
display(spark.sql("SELECT * FROM retail.dq.gate_results ORDER BY checked_at DESC LIMIT 2"))
display(spark.sql(f"""
  SELECT primary_reason, COUNT(*) AS lines
  FROM retail.dq.transactions_quarantine
  WHERE substring(invoice_date_raw, 1, 10) = '{DAY}' GROUP BY primary_reason ORDER BY lines DESC"""))
display(spark.sql(f"""
  SELECT business_date, SUM(net_sales) AS net_sales, SUM(fact_lines) AS fact_lines
  FROM retail.gold.daily_sales
  WHERE business_date BETWEEN date_sub(DATE'{DAY}', 7) AND date_add(DATE'{DAY}', 7)
  GROUP BY business_date ORDER BY business_date"""))

# COMMAND ----------

# 4. Restore Bronze: reverse exactly the change in cell 2 (the day had no negative prices before, checked in cell 2)
res = spark.sql(f"""
  UPDATE retail.bronze.transactions
  SET price = substring(price, 2)
  WHERE substring(invoice_date, 1, 10) = '{DAY}' AND price LIKE '-%'""").collect()
print("restored at (UTC):", datetime.now(timezone.utc).isoformat(timespec="seconds"), "| rows changed:", res[0]["num_affected_rows"])
# Now run silver_gold_gate again, then cell 5.

# COMMAND ----------

# 5. Verify: no negative prices on the day, Gold's day back to its before-state (cell 1), gate passed
display(spark.sql(f"""
  SELECT COUNT_IF(price LIKE '-%') AS negative_prices FROM retail.bronze.transactions
  WHERE substring(invoice_date, 1, 10) = '{DAY}'"""))
display(spark.sql(f"""
  SELECT business_date, SUM(net_sales) AS net_sales, SUM(fact_lines) AS fact_lines
  FROM retail.gold.daily_sales WHERE business_date = DATE'{DAY}' GROUP BY business_date"""))
display(spark.sql("SELECT * FROM retail.dq.gate_results ORDER BY checked_at DESC LIMIT 1"))