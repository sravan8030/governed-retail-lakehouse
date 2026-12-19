# Databricks notebook source
# MAGIC %md
# MAGIC # Erase one customer (right to erasure, D042)
# MAGIC Removes every line of one customer from the raw landing files, batch Bronze and the customer key map, then the
# MAGIC pipelines rebuild Silver, quarantine and Gold without them. The customer is named by **customer_key** only:
# MAGIC the real ID is looked up from the key map and never printed, so neither this notebook's output nor query
# MAGIC history holds it.
# MAGIC
# MAGIC Order matters (docs/data_protection.md, erasure):
# MAGIC 1. Feed files (`feed/`, `feed_staging/`): drop the customer's lines, keep every other line byte for byte.
# MAGIC    `bronze_stream` reloads from `feed/` on a full refresh; notebooks 31 and 33 read `feed_staging/`.
# MAGIC 2. Delete the original `.xlsx` and the two yearly CSVs: loaded already, kept only as copies (provenance in journal.md).
# MAGIC 3. Delete the lines from `retail.bronze.transactions`.
# MAGIC 4. Delete the customer from `retail.governance.customer_key_map`, only after Bronze, or the key map refill would
# MAGIC    give the ID a new key.
# MAGIC
# MAGIC Afterwards, outside this notebook: Full refresh `bronze_stream`, run the job `silver_gold_gate`, rerun the inventory,
# MAGIC then purge Delta history (REORG ... APPLY (PURGE), VACUUM).
# MAGIC
# MAGIC Run as a member of pii_readers and retail_all_regions, otherwise the mask and the row filter hide the customer
# MAGIC and the erasure silently misses rows. `dry_run = true` (the default) only reports.

# COMMAND ----------

import csv
import io

dbutils.widgets.text("customer_key", "")
dbutils.widgets.dropdown("dry_run", "true", ["true", "false"])
customer_key = int(dbutils.widgets.get("customer_key"))
dry_run = dbutils.widgets.get("dry_run") == "true"

LANDING = "/Volumes/retail/bronze/landing"
FEED_DIRS = [f"{LANDING}/feed", f"{LANDING}/feed_staging"]
DELETE_FILES = [f"{LANDING}/online_retail_II.xlsx", f"{LANDING}/online_retail_2009_2010.csv",
                f"{LANDING}/online_retail_2010_2011.csv"]

rows = spark.sql("SELECT customer_id FROM retail.governance.customer_key_map WHERE customer_key = :k",
                 args={"k": customer_key}).collect()
assert len(rows) == 1, f"customer_key {customer_key}: expected 1 key-map row, found {len(rows)}"
cid = rows[0]["customer_id"]
assert cid and cid.isdigit() and len(cid) == 5 and cid != "*****", "ID masked or malformed: run as a member of pii_readers"
print("customer_key:", customer_key, "| dry_run:", dry_run)

# COMMAND ----------

# 1. Inventory: every place the customer is, counts only. Run before and after.
def inventory():
    spark.sql("SELECT :c AS customer_id", args={"c": cid}).createOrReplaceTempView("erase_id")
    q = f"""
    SELECT 'governance.customer_key_map' AS location, '' AS detail, COUNT(*) AS n
      FROM retail.governance.customer_key_map WHERE customer_key = {customer_key}
    UNION ALL SELECT 'bronze.transactions', _source_file, COUNT(*) FROM retail.bronze.transactions
      WHERE customer_id = (SELECT customer_id FROM erase_id) GROUP BY _source_file
    UNION ALL SELECT 'bronze.transactions_stream', _source_file, COUNT(*) FROM retail.bronze.transactions_stream
      WHERE customer_id = (SELECT customer_id FROM erase_id) GROUP BY _source_file
    UNION ALL SELECT 'landing CSV', replace(_metadata.file_path, 'dbfs:{LANDING}/', ''), COUNT(*)
      FROM read_files('{LANDING}/', format => 'csv', header => true, recursiveFileLookup => true, pathGlobFilter => '*.csv')
      WHERE `Customer ID` = (SELECT customer_id FROM erase_id) GROUP BY _metadata.file_path
    UNION ALL SELECT 'silver.transactions', '', COUNT(*) FROM retail.silver.transactions WHERE customer_key = {customer_key}
    UNION ALL SELECT 'dq.transactions_quarantine', '', COUNT(*) FROM retail.dq.transactions_quarantine WHERE customer_key = {customer_key}
    UNION ALL SELECT 'gold.fact_sales', '', COUNT(*) FROM retail.gold.fact_sales WHERE customer_key = {customer_key}
    UNION ALL SELECT 'gold.dim_customer', '', COUNT(*) FROM retail.gold.dim_customer WHERE customer_key = {customer_key}
    """
    return spark.sql(q).orderBy("location", "detail")

before = inventory()
display(before)
present = [p for p in DELETE_FILES if any(f.path.endswith(p.split("/")[-1]) for f in dbutils.fs.ls(LANDING))]
print("files to delete that exist:", [p.split("/")[-1] for p in present])

# COMMAND ----------

# 2. Feed files: drop the customer's lines and keep every other line exactly as it was.
#    Spark wrote these files with backslash escapes, so parse each line the same way to find the Customer ID field.
def rewrite(path):
    local = path.replace("dbfs:", "")
    with open(local, "r", encoding="utf-8", newline="") as fh:
        lines = fh.read().splitlines(keepends=True)
    header = next(csv.reader([lines[0]]))
    idx = header.index("Customer ID")
    keep, dropped = [lines[0]], 0
    for line in lines[1:]:
        fields = next(csv.reader([line], escapechar="\\", doublequote=False))
        if len(fields) > idx and fields[idx].strip() == cid:
            dropped += 1
        else:
            keep.append(line)
    if dropped and not dry_run:
        with open(local, "w", encoding="utf-8", newline="") as fh:
            fh.write("".join(keep))
    return len(lines) - 1, dropped

changed = []
for d in FEED_DIRS:
    for f in dbutils.fs.ls(d):
        if f.name.endswith(".csv"):
            total, dropped = rewrite(f.path)
            if dropped:
                changed.append((d.split("/")[-1] + "/" + f.name, total, dropped))
for c in changed:
    print(f"{'would drop' if dry_run else 'dropped'} {c[2]} of {c[1]} lines in {c[0]}")

# COMMAND ----------

# 3. Delete the copies that are loaded and no longer needed (decision on 19 Dec; provenance stays in journal.md).
for p in present:
    print(("would delete " if dry_run else "deleted ") + p.split("/")[-1])
    if not dry_run:
        dbutils.fs.rm(p)

# COMMAND ----------

# 4. Batch Bronze, then the key map. In this order: the key-map refill (sql/16 step 3) gives a key to any ID still in Bronze.
if dry_run:
    n = spark.sql("SELECT COUNT(*) AS n FROM retail.bronze.transactions WHERE customer_id = (SELECT customer_id FROM erase_id)").first()["n"]
    print("would delete from bronze.transactions:", n, "| from customer_key_map: 1")
else:
    r1 = spark.sql("DELETE FROM retail.bronze.transactions WHERE customer_id = (SELECT customer_id FROM erase_id)").first()
    r2 = spark.sql(f"DELETE FROM retail.governance.customer_key_map WHERE customer_key = {customer_key}").first()
    print("deleted from bronze.transactions:", r1["num_affected_rows"], "| from customer_key_map:", r2["num_affected_rows"])

# COMMAND ----------

# 5. After: what is left (expect 0 in files, batch Bronze and the key map; the stream, Silver and Gold change only after
#    the Full refresh of bronze_stream and the run of silver_gold_gate).
if not dry_run:
    display(inventory())