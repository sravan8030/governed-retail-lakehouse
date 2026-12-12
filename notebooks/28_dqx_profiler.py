# Databricks notebook source
# /// script
# [tool.databricks.environment]
# environment_version = "6"
# dependencies = [
#   "databricks-labs-dqx==0.17.2",
# ]
# ///
# MAGIC %md
# MAGIC # DQX profiler: candidate rules against the governed ones (plan, 9 Dec)
# MAGIC The profiler looks at the data and proposes checks. Each candidate is then accepted or rejected
# MAGIC against `rules/silver_transactions.yaml`, with a reason, in `docs/rule_review_log.md`.
# MAGIC Read only: nothing is written to any table. Run as yourself (pii_readers, retail_all_regions), cell by cell.

# COMMAND ----------

# 1. Paths, the governed rules, and the pipeline's staging view (same approach as notebook 25)
import os, re, yaml
from pyspark.sql import functions as F

REPO = os.path.dirname(os.getcwd())
RULES_FILE = os.path.join(REPO, "rules", "silver_transactions.yaml")
PIPELINE_FILE = os.path.join(REPO, "pipelines", "silver", "silver_transactions.sql")

sql = open(PIPELINE_FILE).read()
body = re.search(r"CREATE TEMPORARY VIEW transactions_staged AS\n(.*?);\n", sql, re.S).group(1)
spark.sql("CREATE OR REPLACE TEMPORARY VIEW transactions_staged AS\n" + body)

# Profile only the typed business columns: raw strings, lineage and lookup columns would just add noise
COLUMNS = ["invoice", "invoice_type", "stock_code", "line_type", "quantity", "price", "line_value",
           "invoice_ts", "customer_id", "country", "country_code"]
staged = spark.table("transactions_staged").select(*COLUMNS)
print("staged rows:", staged.count())   # expect 1,067,371

# COMMAND ----------

# 2. Profile the staged data (before any rule is applied).
#    The profiler samples by default (a fraction and a row limit); ask for the whole table so the
#    candidates are not built from a few thousand rows. Check the printed row count in the summary.
from databricks.labs.dqx.profiler.profiler import DQProfiler
from databricks.sdk import WorkspaceClient

ws = WorkspaceClient()
profiler = DQProfiler(ws)
options = {"sample_fraction": 1.0, "limit": 2_000_000}
summary_stats, profiles = profiler.profile(staged, options=options)

for col, stats in summary_stats.items():
    print(col, {k: stats.get(k) for k in ("count", "count_null", "count_non_null", "min", "max", "distinct_count") if k in stats})

# COMMAND ----------

# 3. The profiler's raw findings, one row per proposed check
display(spark.createDataFrame(
    [(p.name, p.column, str(p.parameters)[:200], p.description) for p in profiles],
    "profile STRING, column STRING, parameters STRING, description STRING"))

# COMMAND ----------

# 4. Turn the findings into candidate DQX checks (metadata form, like our generated file)
from databricks.labs.dqx.profiler.generator import DQGenerator

generator = DQGenerator(ws)
candidates = generator.generate_dq_rules(profiles)
print(len(candidates), "candidate checks")
print(yaml.safe_dump(candidates, sort_keys=False))   # copy this into the review log

# COMMAND ----------

# 5. How many staged rows would each candidate flag? A candidate built from the data should flag
#    few rows on the same data; the question for review is whether those rows are real defects.
from databricks.labs.dqx.engine import DQEngine

dq_engine = DQEngine(ws)
status = dq_engine.validate_checks(candidates)
print("candidates valid:", not status.has_errors)

flagged = dq_engine.apply_checks_by_metadata(staged, candidates)
hits = (flagged.select(F.explode(F.concat(F.coalesce("_errors", F.array()), F.coalesce("_warnings", F.array()))).alias("x"))
        .groupBy(F.col("x.name").alias("candidate")).agg(F.count("*").alias("rows_flagged")))
display(hits.orderBy(F.desc("rows_flagged")))

# COMMAND ----------

# 6. Side by side with the governed rules: which columns each side covers
with open(RULES_FILE) as f:
    governed = yaml.safe_load(f)
rule_rows = [(r["id"], r["name"], r.get("cde", ""), r.get("criticality", ""), r.get("on_fail", ""))
             for r in governed.get("row_rules", governed.get("rules", []))]
display(spark.createDataFrame(rule_rows, "id STRING, name STRING, cde STRING, criticality STRING, on_fail STRING"))

# COMMAND ----------

# 7. The trap: profile Silver (data that already passed the rules) and compare ranges with step 2.
#    A profiler learns "normal" from whatever it is shown. Shown dirty data, it calls defects normal;
#    shown clean data, it proposes rules that only restate the existing ones.
silver = spark.table("retail.silver.transactions").select(*[c for c in COLUMNS if c in spark.table("retail.silver.transactions").columns])
summary_silver, profiles_silver = profiler.profile(silver, options=options)
for col in ("quantity", "price", "invoice_ts"):
    if col in summary_stats and col in summary_silver:
        print(col, "staged:", summary_stats[col].get("min"), "to", summary_stats[col].get("max"),
              "| silver:", summary_silver[col].get("min"), "to", summary_silver[col].get("max"))
