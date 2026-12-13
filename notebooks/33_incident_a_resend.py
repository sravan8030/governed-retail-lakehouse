# Databricks notebook source
# /// script
# [tool.databricks.environment]
# environment_version = "6"
# ///
# MAGIC %md
# MAGIC # Incident A (simulated): a day's file resent under a new name (plan, 14 Dec)
# MAGIC The source resends 2 Dec 2011 as `transactions_2011-12-02_resend.csv`. Auto Loader treats a file as new by its
# MAGIC name and path, not its content, so the hypothesis is that the day loads twice and the monitor's volume checks alert.
# MAGIC
# MAGIC 1. Run cell 1 (plant) and note the time. 2. Run the job `feed_monitor_daily` with `through_date` = 2011-12-02.
# MAGIC 3. Run cells 2 and 3 (what the monitor saw, what reached the table). 4. Contain and fix with cell 4, then a
# MAGIC Full refresh of `bronze_stream`, then cell 5. Times printed here go into the post-mortem in `docs/incidents.md`.

# COMMAND ----------

# 1. Plant: the source resends the day under a new name
from datetime import datetime, timezone
FEED = "/Volumes/retail/bronze/landing/feed"
STAGING = "/Volumes/retail/bronze/landing/feed_staging"
dbutils.fs.cp(f"{STAGING}/transactions_2011-12-02.csv", f"{FEED}/transactions_2011-12-02_resend.csv")
print("planted at (UTC):", datetime.now(timezone.utc).isoformat(timespec="seconds"))
print([f.name for f in dbutils.fs.ls(FEED) if "2011-12-02" in f.name])

# COMMAND ----------

# 2. What the monitor saw for 2 Dec (newest run first)
display(spark.sql("""
  SELECT checked_at, run_id, check_name, status, detail
  FROM retail.dq.monitor_results
  WHERE check_date = '2011-12-02' AND monitor_version = 'v2'
  ORDER BY checked_at DESC, check_name"""))

# COMMAND ----------

# 3. What reached the streaming Bronze, and what is downstream of it (lineage impact)
display(spark.sql("""
  SELECT _source_file, COUNT(*) AS lines, MIN(_loaded_at) AS loaded_at
  FROM retail.bronze.transactions_stream
  WHERE substring(invoice_date, 1, 10) = '2011-12-02'
  GROUP BY _source_file ORDER BY _source_file"""))
display(spark.sql("""
  SELECT DISTINCT target_table_full_name AS downstream, entity_type
  FROM system.access.table_lineage
  WHERE source_table_full_name = 'retail.bronze.transactions_stream' AND target_table_full_name IS NOT NULL"""))

# COMMAND ----------

# 4. Contain and fix: remove the resent file from the landing folder.
#    Then Full refresh bronze_stream so the table and everything built from it reload without it.
#    (In production, deleting the rows in place is possible, but every streaming reader downstream would then need
#    to skip that change; a Full refresh is the simpler, provable fix here.)
dbutils.fs.rm(f"{FEED}/transactions_2011-12-02_resend.csv")
print("removed at (UTC):", datetime.now(timezone.utc).isoformat(timespec="seconds"))
print([f.name for f in dbutils.fs.ls(FEED) if "2011-12-02" in f.name])

# COMMAND ----------

# 5. Verify after the Full refresh: one file for 2 Dec, and the table back to the expected total
display(spark.sql("""
  SELECT COUNT(*) AS rows,
         COUNT(DISTINCT _source_file) AS files,
         COUNT_IF(_source_file LIKE '%resend%') AS resend_rows
  FROM retail.bronze.transactions_stream"""))
# expect rows = 1,044,848 (all 604 daily files, as before the incident), files = 604, resend_rows = 0