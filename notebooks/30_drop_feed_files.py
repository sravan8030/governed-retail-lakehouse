# Databricks notebook source
# /// script
# [tool.databricks.environment]
# environment_version = "6"
# ///
# MAGIC %md
# MAGIC # Drop feed files (simulate arrival)
# MAGIC Copies daily files from `landing/feed_staging/` into `landing/feed/` (the folder Auto Loader watches)
# MAGIC for every day up to and including the chosen date that is not there yet. Run again with a later date to
# MAGIC "receive" more days. Files already in `feed/` are never touched, as a real landing zone would behave.
# MAGIC
# MAGIC Interactive: set `THROUGH` below. In a job: pass the parameter `through_date`, which overrides `THROUGH`.
# MAGIC (Widgets keep their first value, so changing a default in code doesn't take effect.)

# COMMAND ----------

spark.conf.set("spark.sql.session.timeZone", "UTC")  # D034: dates never depend on who runs this
THROUGH = "2009-12-14"   # interactive runs: last day to "receive"

def job_parameter(name):
    """Value passed by a job task, or None when run interactively (no such widget)."""
    try:
        value = dbutils.widgets.get(name)
        return value or None
    except Exception:
        return None

through = job_parameter("through_date") or THROUGH
print("through:", through)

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