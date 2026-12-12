# Databricks notebook source
# MAGIC %md
# MAGIC # Drop feed files (simulate arrival)
# MAGIC Copies daily files from `landing/feed_staging/` into `landing/feed/` (the folder Auto Loader watches)
# MAGIC for every day up to and including `through_date` that is not there yet. Run again with a later date to
# MAGIC "receive" more days. Files already in `feed/` are never touched, as a real landing zone would behave.

# COMMAND ----------

dbutils.widgets.text("through_date", "2009-12-07")
through = dbutils.widgets.get("through_date")

LANDING = "/Volumes/retail/bronze/landing"
STAGING, FEED = f"{LANDING}/feed_staging", f"{LANDING}/feed"
dbutils.fs.mkdirs(FEED)

already = {f.name for f in dbutils.fs.ls(FEED)}
todo = sorted(f for f in dbutils.fs.ls(STAGING)
              if f.name.endswith(".csv") and f.name[13:23] <= through and f.name not in already)
for f in todo:
    dbutils.fs.cp(f.path, f"{FEED}/{f.name}")
print(f"dropped {len(todo)} files: {todo[0].name if todo else '-'} to {todo[-1].name if todo else '-'}")
print("files now in feed:", len(dbutils.fs.ls(FEED)))
