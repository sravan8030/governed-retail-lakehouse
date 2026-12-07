# Databricks notebook source
# /// script
# [tool.databricks.environment]
# environment_version = "6"
# dependencies = [
#   "databricks-labs-dqx==0.17.2",
# ]
# ///
# MAGIC %md
# MAGIC # DQX with the governed rules (7 Dec)
# MAGIC The 20 row rules from `rules/silver_transactions.yaml`, generated as DQX checks
# MAGIC (`rules/generated/silver_transactions.dqx.yml`), applied to the same staging row the Silver pipeline uses.
# MAGIC Target: DQX and the pipeline agree exactly, rule by rule.
# MAGIC Read only: nothing is written to any table. Run as yourself (pii_readers, retail_all_regions), cell by cell.

# COMMAND ----------

# 1. Paths in the Git folder: this notebook sits in notebooks/, the repo root is one level up
import os, re, yaml
REPO = os.path.dirname(os.getcwd())
CHECKS_FILE = os.path.join(REPO, "rules", "generated", "silver_transactions.dqx.yml")
PIPELINE_FILE = os.path.join(REPO, "pipelines", "silver", "silver_transactions.sql")
print(REPO)

# COMMAND ----------

# 2. Load the generated checks and validate them
from databricks.labs.dqx.engine import DQEngine
from databricks.sdk import WorkspaceClient

dq_engine = DQEngine(WorkspaceClient())
with open(CHECKS_FILE) as f:
    checks = yaml.safe_load(f)
status = dq_engine.validate_checks(checks)
print(len(checks), "checks;", sum(c["criticality"] == "error" for c in checks), "error,",
      sum(c["criticality"] == "warn" for c in checks), "warn; has_errors:", status.has_errors)

# COMMAND ----------

# 3. The staging row: the pipeline's own transactions_staged definition, taken from the generated SQL
#    so DQX sees exactly the columns the expectations see. A temporary view in this session only.
sql = open(PIPELINE_FILE).read()
body = re.search(r"CREATE TEMPORARY VIEW transactions_staged AS\n(.*?);\n", sql, re.S).group(1)
spark.sql("CREATE OR REPLACE TEMPORARY VIEW transactions_staged AS\n" + body)
staged = spark.table("transactions_staged")
print("staged rows:", staged.count())          # expect 1,067,371 (all of Bronze)

# COMMAND ----------

# 4. Apply every check; DQX adds _errors and _warnings (arrays of failed checks, NULL when none)
from pyspark.sql import functions as F
checked = dq_engine.apply_checks_by_metadata(staged, checks).cache()
summary = checked.select(
    F.count("*").alias("rows"),
    F.sum(F.when(F.size(F.coalesce("_errors", F.array())) == 0, 1).otherwise(0)).alias("no_errors"),
    F.sum(F.when(F.size(F.coalesce("_errors", F.array())) > 0, 1).otherwise(0)).alias("with_errors"),
)
display(summary)   # targets: no_errors 1,033,019 (Silver); with_errors 34,352 (quarantine)

# COMMAND ----------

# 5. Rule by rule, error checks: DQX failures against the pipeline's quarantine reasons. Target: difference 0 on every row.
dqx_err = (checked.select(F.explode("_errors").alias("e"))
           .groupBy(F.col("e.name").alias("reason")).agg(F.count("*").alias("dqx")))
pipe_err = (spark.table("retail.dq.transactions_quarantine")
            .select(F.explode("quarantine_reasons").alias("reason"))
            .groupBy("reason").agg(F.count("*").alias("pipeline")))
display(dqx_err.join(pipe_err, "reason", "full")
        .na.fill(0).withColumn("difference", F.col("dqx") - F.col("pipeline")).orderBy("reason"))

# COMMAND ----------

# 6. Warn checks: DQX warnings on rows with no errors, against the flag columns kept in Silver. Target: difference 0.
flag_of = {"is_free_item": "is_free_item", "price_inconsistent": "price_inconsistent",
           "non_trading_day": "non_trading_day", "country_not_iso": "country_not_iso"}
dqx_warn = (checked.where(F.size(F.coalesce("_errors", F.array())) == 0)
            .select(F.explode("_warnings").alias("w"))
            .groupBy(F.col("w.name").alias("flag")).agg(F.count("*").alias("dqx")))
silver = spark.table("retail.silver.transactions")
pipe_warn = silver.select([F.sum(F.col(c).cast("int")).alias(c) for c in flag_of.values()])
pipe_warn = pipe_warn.selectExpr("stack(4, " + ", ".join(f"'{c}', {c}" for c in flag_of.values()) + ") as (flag, pipeline)")
display(dqx_warn.join(pipe_warn, "flag", "full").na.fill(0)
        .withColumn("difference", F.col("dqx") - F.col("pipeline")).orderBy("flag"))

# COMMAND ----------

# 7. What DQX records for one quarantined row, compared with the pipeline's label-only reasons
display(checked.where(F.size(F.coalesce("_errors", F.array())) > 1)
        .select("invoice", "stock_code", "quantity_raw", "price_raw", "_errors").limit(5))

# COMMAND ----------

# 8. The split DQX offers, for comparison with the pipeline's two outputs
valid_df, quarantine_df = dq_engine.apply_checks_by_metadata_and_split(staged, checks)
print("valid:", valid_df.count(), " quarantined:", quarantine_df.count())