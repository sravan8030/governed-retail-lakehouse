# Databricks notebook source
# /// script
# [tool.databricks.environment]
# environment_version = "6"
# ///
# MAGIC %md
# MAGIC # Schema drift test (plan, 10 Dec)
# MAGIC Three small, clearly named test files (100 real rows each, from the 1 Dec 2011 staging file) are written
# MAGIC straight into `landing/feed/`, each with one realistic change from the source:
# MAGIC - **A** the source adds a column (`Channel`)
# MAGIC - **B** the source renames a column (`Price` becomes `UnitPrice`)
# MAGIC - **C** the source changes a value's format (quantity `6` becomes `6.0`)
# MAGIC
# MAGIC Run cells 1 and 2, then run the `bronze_stream` pipeline (normal run), then cells 3 to 5.
# MAGIC Cell 6 removes the test files; after it, Full refresh the pipeline so the test rows leave the table.

# COMMAND ----------

# 1. 100 real rows, exactly as staged (all strings, spaces kept)
FEED = "/Volumes/retail/bronze/landing/feed"
SOURCE_FILE = "/Volumes/retail/bronze/landing/feed_staging/transactions_2011-12-01.csv"
base = spark.read.option("header", True).csv(SOURCE_FILE).limit(100).toPandas()
print(base.shape, list(base.columns))   # expect (100, 8)

# COMMAND ----------

# 2. Write the three drift files into the folder Auto Loader watches
a = base.copy(); a["Channel"] = "web"                                   # A: added column
b = base.rename(columns={"Price": "UnitPrice"})                          # B: renamed column
c = base.copy(); c["Quantity"] = c["Quantity"].astype(str) + ".0"        # C: value format change

files = {"transactions_drift_A_added_column.csv": a,
         "transactions_drift_B_renamed_column.csv": b,
         "transactions_drift_C_quantity_format.csv": c}
for name, df in files.items():
    df.to_csv(f"{FEED}/{name}", index=False)
print([f.name for f in dbutils.fs.ls(FEED) if "drift" in f.name])
# Now run the bronze_stream pipeline (normal run), then continue with cell 3.

# COMMAND ----------

# 3. What Bronze received from each file
display(spark.sql("""
  SELECT _source_file,
         COUNT(*)                     AS rows,
         COUNT(_rescued_data)         AS rows_with_rescued_data,
         COUNT_IF(price IS NULL)      AS price_null,
         COUNT_IF(quantity LIKE '%.%') AS quantity_with_decimal
  FROM retail.bronze.transactions_stream
  WHERE _source_file LIKE 'transactions_drift_%'
  GROUP BY _source_file ORDER BY _source_file"""))

# COMMAND ----------

# 4. What the rescued data looks like
display(spark.sql("""
  SELECT _source_file, invoice, price, quantity, _rescued_data
  FROM retail.bronze.transactions_stream
  WHERE _source_file LIKE 'transactions_drift_%'
  QUALIFY ROW_NUMBER() OVER (PARTITION BY _source_file ORDER BY invoice) <= 2"""))

# COMMAND ----------

# 5. What Silver would do with these rows: the pipeline's own casts (silver_transactions.sql, staging step)
#    R04 fails when quantity doesn't cast to INT; R07 fails when price doesn't cast to DECIMAL
display(spark.sql("""
  SELECT _source_file,
         COUNT_IF(try_cast(quantity AS INT) IS NULL)         AS would_fail_R04_invalid_quantity,
         COUNT_IF(try_cast(price AS DECIMAL(12,4)) IS NULL)  AS would_fail_R07_invalid_price
  FROM retail.bronze.transactions_stream
  WHERE _source_file LIKE 'transactions_drift_%'
  GROUP BY _source_file ORDER BY _source_file"""))

# COMMAND ----------

# 6. Clean up: remove the test files. Then Full refresh the bronze_stream pipeline so the table holds only real days.
for f in dbutils.fs.ls(FEED):
    if f.name.startswith("transactions_drift_"):
        dbutils.fs.rm(f.path)
print("drift files left:", [f.name for f in dbutils.fs.ls(FEED) if "drift" in f.name])