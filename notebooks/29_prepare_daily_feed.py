# Databricks notebook source
# /// script
# [tool.databricks.environment]
# environment_version = "6"
# ///
# MAGIC %md
# MAGIC # Prepare a daily file feed (plan, 10 Dec)
# MAGIC Splits Bronze back into one CSV per trading day, with the source file's original column names,
# MAGIC in `/Volumes/retail/bronze/landing/feed_staging/`. Nothing reads this folder: notebook 30 copies files
# MAGIC from here into `landing/feed/`, which Auto Loader watches, to simulate files arriving day by day.
# MAGIC The old file's copies of 1 to 9 Dec 2010 (source_overlap, 22,523 rows) are left out: a daily feed sends each day once.
# MAGIC Run once, as yourself (pii_readers, retail_all_regions), so the row filter and mask don't cut or blank rows.

# COMMAND ----------

# 1. Rows for the feed, with the source file's own column names
from pyspark.sql import functions as F

LANDING = "/Volumes/retail/bronze/landing"
STAGING = f"{LANDING}/feed_staging"
TMP = f"{LANDING}/_feed_tmp"

bronze = spark.table("retail.bronze.transactions")
overlap = (F.col("_source_file").contains("2009") & (F.substring("invoice_date", 1, 10) >= "2010-12-01"))
feed = (bronze.where(~overlap)
        .select(F.col("invoice").alias("Invoice"), F.col("stock_code").alias("StockCode"),
                F.col("description").alias("Description"), F.col("quantity").alias("Quantity"),
                F.col("invoice_date").alias("InvoiceDate"), F.col("price").alias("Price"),
                F.col("customer_id").alias("Customer ID"), F.col("country").alias("Country"),
                F.substring("invoice_date", 1, 10).alias("feed_date")))
print("bronze:", bronze.count(), " feed rows:", feed.count(), " days:", feed.select("feed_date").distinct().count())
# expect bronze 1,067,371; feed 1,044,848 (= bronze - 22,523); days 604

# COMMAND ----------

# 1b. Clean start: remove earlier feed files (staging and the folder Auto Loader watches).
#     After running this, the bronze_stream pipeline needs a Full refresh so Auto Loader forgets the old files.
for path in (STAGING, f"{LANDING}/feed", TMP):
    try:
        dbutils.fs.rm(path, recurse=True)
    except Exception:
        pass
print("cleared")

# COMMAND ----------

# 2. Write one folder per day, then rename each day's single part file to transactions_YYYY-MM-DD.csv
#    Spark's CSV writer trims leading and trailing spaces by default; turn that off so values stay exactly
#    as received (D004). 19.9% of descriptions carry spaces (F024); the first version lost them (F042).
(feed.repartition("feed_date").write.mode("overwrite")
     .partitionBy("feed_date")
     .option("header", True)
     .option("ignoreLeadingWhiteSpace", False)
     .option("ignoreTrailingWhiteSpace", False)
     .csv(TMP))

dbutils.fs.mkdirs(STAGING)
n = 0
for d in dbutils.fs.ls(TMP):
    if not d.name.startswith("feed_date="):
        continue
    day = d.name.split("=")[1].strip("/")
    parts = [f.path for f in dbutils.fs.ls(d.path) if f.name.startswith("part-") and f.name.endswith(".csv")]
    assert len(parts) == 1, (day, parts)
    dbutils.fs.cp(parts[0], f"{STAGING}/transactions_{day}.csv")
    n += 1
dbutils.fs.rm(TMP, recurse=True)
print("files written:", n)   # expect 604

# COMMAND ----------

# 3. Check: every staged row is back with identical values, not just the same count
#    (read with the same defaults the pipeline uses; EXCEPT ALL keeps duplicates, like Teradata MINUS ALL)
check = spark.read.option("header", True).csv(STAGING)
cols = ["Invoice", "StockCode", "Description", "Quantity", "InvoiceDate", "Price", "Customer ID", "Country"]
print("rows in staging files:", check.count())                                    # expect 1,044,848
print("in feed, not in files:", feed.select(cols).exceptAll(check.select(cols)).count())   # expect 0
print("in files, not in feed:", check.select(cols).exceptAll(feed.select(cols)).count())   # expect 0