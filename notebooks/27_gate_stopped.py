# Databricks notebook source
# /// script
# [tool.databricks.environment]
# environment_version = "6"
# ///
# MAGIC %md
# MAGIC # Gate stopped (task 5 of the job `silver_gold_gate`)
# MAGIC Runs only when the gate fails. Shows the evidence for this run, then fails the job on purpose,
# MAGIC so the run shows as failed and the failure notification goes out. Gold was not refreshed.

# COMMAND ----------

spark.conf.set("spark.sql.session.timeZone", "UTC")  # D034: dates never depend on who runs this
dbutils.widgets.text("job_run_id", "manual")
job_run_id = dbutils.widgets.get("job_run_id")
evidence = spark.sql(f"""
SELECT * FROM retail.dq.gate_results
WHERE job_run_id = '{job_run_id}'
ORDER BY checked_at DESC
LIMIT 1
""")
display(evidence)

# COMMAND ----------

r = evidence.first()
failed = [name for name, ok in [("T01 rows conserve", r.t01_pass if r else None),
                                ("T02 value reconciles", r.t02_pass if r else None),
                                ("T03 quarantine rate", r.t03_pass if r else None)] if not ok]
raise Exception(f"Promotion gate stopped Gold for run {job_run_id}: failed {', '.join(failed) or 'no evidence row found'}")