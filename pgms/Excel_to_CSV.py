# Databricks notebook source
# MAGIC %md
# MAGIC # Excel to CSV (run once, 2 Nov 2026)
# MAGIC Converts both sheets of the source file `online_retail_II.xlsx` (UCI dataset 502, provenance in journal.md, 14 Dec)
# MAGIC to CSV in the landing volume. Every column is read as text (`dtype=str`), so dates and IDs are not reformatted.
# MAGIC Output: `online_retail_2009_2010.csv` (525,461 rows) and `online_retail_2010_2011.csv` (541,910 rows).

# COMMAND ----------

# MAGIC %pip install openpyxl

# COMMAND ----------

dbutils.library.restartPython()

# COMMAND ----------

import pandas as pd

source = "/Volumes/retail/bronze/landing/online_retail_II.xlsx"
sheets = ["Year 2009-2010", "Year 2010-2011"]
for sheet in sheets:
    df = pd.read_excel(source, sheet_name=sheet, dtype=str)
    target = f"/Volumes/retail/bronze/landing/online_retail_{sheet[-9:].replace('-', '_')}.csv"
    df.to_csv(target, index=False)
    print(f"{sheet}: {len(df):,} rows written to {target}")