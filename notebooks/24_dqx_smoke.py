# Databricks notebook source
# /// script
# [tool.databricks.environment]
# environment_version = "6"
# dependencies = [
#   "databricks-labs-dqx==0.17.2",
# ]
# ///
# MAGIC %md
# MAGIC # DQX smoke test (5 Dec, before the 7 Dec DQX day)
# MAGIC Does DQX install and run on Free Edition serverless? One built-in check and one of our own rules (R14),
# MAGIC on a 1,000-row sample of Bronze (Silver no longer holds customer_id). Read only: nothing is written.
# MAGIC Run as yourself, cell by cell, on serverless.

# COMMAND ----------

# MAGIC %pip install databricks-labs-dqx==0.17.2

# COMMAND ----------

dbutils.library.restartPython()

# COMMAND ----------

# 1. Installed version
from importlib.metadata import version
print("databricks-labs-dqx", version("databricks-labs-dqx"))

# COMMAND ----------

# 2. Engine. WorkspaceClient picks up the notebook's own identity; no token needed.
from databricks.labs.dqx.engine import DQEngine
from databricks.sdk import WorkspaceClient

dq_engine = DQEngine(WorkspaceClient())

# COMMAND ----------

# 3. Two checks as metadata, the same shape as a YAML file:
#    a built-in function, and R14 from rules/silver_transactions.yaml as a SQL expression.
#    A null result counts as a failure in our rules (coalesce to false), so the expression keeps that.
checks = [
    {
        "name": "invoice_not_null",
        "criticality": "error",
        "check": {"function": "is_not_null", "arguments": {"column": "invoice"}},
    },
    {
        "name": "r14_customer_id_format",
        "criticality": "error",
        "check": {
            "function": "sql_expression",
            "arguments": {
                "expression": "coalesce(customer_id IS NULL OR customer_id RLIKE '^[0-9]{5}$', false)",
                "msg": "invalid_customer_id",
            },
        },
    },
]

# Validate the metadata before applying it
status = dq_engine.validate_checks(checks)
print("has_errors:", status.has_errors)
print(status)

# COMMAND ----------

# 4. Apply to a small sample. Silver has no customer_id (only the surrogate key), so R14 needs a source
#    that has it: Bronze, read as yourself (pii_readers sees real IDs; others see ***** and R14 fails them).
df = spark.table("retail.bronze.transactions").limit(1000)

valid_df, quarantine_df = dq_engine.apply_checks_by_metadata_and_split(df, checks)
print("input:", df.count(), " valid:", valid_df.count(), " quarantined:", quarantine_df.count())

# COMMAND ----------

# 5. What DQX adds to a quarantined row: the _errors and _warnings columns
display(quarantine_df.select("invoice", "customer_id", "_errors").limit(10))

# COMMAND ----------

# 6. Prove the split can quarantine: two made-up rows that break the rules, added to the sample in memory only.
#    Expect: valid 1,000, quarantined 2, each with the rule that failed in _errors.
from pyspark.sql import Row
bad_rows = spark.createDataFrame(
    [Row(invoice=None, customer_id="12345"),       # breaks invoice_not_null
     Row(invoice="999999", customer_id="123")],    # breaks R14 (not 5 digits)
    "invoice string, customer_id string",
)
test_df = df.unionByName(bad_rows, allowMissingColumns=True)
valid_df, quarantine_df = dq_engine.apply_checks_by_metadata_and_split(test_df, checks)
print("input:", test_df.count(), " valid:", valid_df.count(), " quarantined:", quarantine_df.count())
display(quarantine_df.select("invoice", "customer_id", "_errors"))