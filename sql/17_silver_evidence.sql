-- 17_silver_evidence.sql
-- Evidence for each build of the silver_transactions pipeline (D022). Rerun after every build.
-- Run as a member of pii_readers and retail_all_regions, as the pipeline does: Bronze is filtered and masked otherwise.

-- E1. Conservation (T01): every Bronze row is in exactly one of Silver or quarantine
SELECT b.bronze_rows, s.silver_rows, q.quarantine_rows,
       b.bronze_rows - s.silver_rows - q.quarantine_rows AS unaccounted          -- target: 0
FROM (SELECT COUNT(*) AS bronze_rows     FROM retail.bronze.transactions)       b,
     (SELECT COUNT(*) AS silver_rows     FROM retail.silver.transactions)       s,
     (SELECT COUNT(*) AS quarantine_rows FROM retail.dq.transactions_quarantine) q;

-- E2. Value reconciles (T02). Rows whose quantity or price did not convert are counted in E1, not here
SELECT b.bronze_value, s.silver_value, q.quarantine_value,
       b.bronze_value - s.silver_value - q.quarantine_value AS value_difference  -- target: 0
FROM (SELECT SUM(try_cast(quantity AS INT) * try_cast(price AS DECIMAL(12,4))) AS bronze_value
      FROM retail.bronze.transactions) b,
     (SELECT SUM(line_value) AS silver_value FROM retail.silver.transactions) s,
     (SELECT SUM(try_cast(quantity_raw AS INT) * try_cast(price_raw AS DECIMAL(12,4))) AS quarantine_value
      FROM retail.dq.transactions_quarantine) q;

-- E3. Quarantine rate (T03): the gate threshold is 5%
SELECT ROUND(100 * q.n / b.n, 2) AS quarantine_pct,                              -- expect about 3.2
       q.n / b.n <= 0.05         AS within_threshold
FROM (SELECT COUNT(*) AS n FROM retail.dq.transactions_quarantine) q,
     (SELECT COUNT(*) AS n FROM retail.bronze.transactions) b;

-- E4. Quarantine by reason. A row can fail several rules, so the all_reasons counts add up to more than the rows.
-- Benchmarks from profiling: source_overlap 22,523 (sized 29 Nov); test_record 17 (F019); duplicate_in_file near 11,491 (F008)
SELECT primary_reason, COUNT(*) AS total_rows
FROM retail.dq.transactions_quarantine
GROUP BY primary_reason
ORDER BY total_rows DESC;

SELECT reason, COUNT(*) AS rows_failing
FROM retail.dq.transactions_quarantine
LATERAL VIEW explode(quarantine_reasons) r AS reason
GROUP BY reason
ORDER BY rows_failing DESC;

-- E5. Silver has no whole-line duplicates left (target: 0 rows).
-- Benchmark: Silver rows should be at most the 1,033,036 distinct Bronze lines (F008)
SELECT invoice, stock_code, description, quantity, price, invoice_ts, customer_key, country, COUNT(*) AS copies
FROM retail.silver.transactions
GROUP BY ALL
HAVING COUNT(*) > 1;

-- E6. No raw customer ID in either output (target: 0 rows)
SELECT table_schema, table_name, column_name
FROM retail.information_schema.columns
WHERE ((table_schema = 'silver' AND table_name = 'transactions')
    OR (table_schema = 'dq'     AND table_name = 'transactions_quarantine'))
  AND lower(column_name) LIKE '%customer_id%';

-- E7. Silver profile: line types, flags and write-off reasons, to compare with the findings
SELECT line_type, COUNT(*) AS total_rows, SUM(line_value) AS value
FROM retail.silver.transactions
GROUP BY line_type
ORDER BY total_rows DESC;

SELECT COUNT_IF(is_free_item)        AS free_items,           -- D023: 61 (product at 0 with a customer)
       COUNT_IF(price_inconsistent)  AS price_inconsistent,   -- F018: 2 (the two lines of invoice 507637)
       COUNT_IF(non_trading_day)     AS non_trading_day,      -- D018: 0
       COUNT_IF(country_not_iso)     AS country_not_iso,      -- D019: about 2,535 before duplicates are removed
       COUNT_IF(is_stock_movement AND stock_direction = 'out') AS stock_out,  -- F013: 3,393 after duplicates (3,457 in Bronze)
       COUNT_IF(is_stock_movement AND stock_direction = 'in')  AS stock_in,   -- D023: about 2,511
       COUNT_IF(NOT has_customer)    AS no_customer           -- F006: about 243,007 before duplicates are removed
FROM retail.silver.transactions;

SELECT stock_direction, movement_reason_code, COUNT(*) AS total_rows, SUM(quantity) AS units
FROM retail.silver.transactions
WHERE is_stock_movement
GROUP BY ALL
ORDER BY stock_direction, total_rows DESC;

-- E8. Expectation results from the pipeline event log, by run and flow.
-- transactions_checked is a temporary view read by both outputs, so it is evaluated once per output and each
-- run records every count twice, once per flow (F031). Each flow sees all Bronze rows: read one flow of the latest run.
-- Each error rule's failed count should match E4 (all reasons); warn rules show their flag counts before quarantine.
SELECT update_id, flow, e.name AS rule, SUM(e.passed_records) AS passed, SUM(e.failed_records) AS failed
FROM (
  SELECT origin.update_id AS update_id,
         origin.flow_name AS flow,
         explode(from_json(details:flow_progress.data_quality.expectations,
         'array<struct<name:string,dataset:string,passed_records:bigint,failed_records:bigint>>')) AS e
  FROM event_log(TABLE(retail.silver.transactions))
  WHERE event_type = 'flow_progress'
    AND details:flow_progress.data_quality.expectations IS NOT NULL
)
GROUP BY ALL
ORDER BY update_id, flow, rule;

-- E9. Governance on the new objects: owner and tags
SELECT table_schema, table_name, table_type, table_owner
FROM retail.information_schema.tables
WHERE (table_schema = 'silver' AND table_name = 'transactions')
   OR (table_schema = 'dq'     AND table_name = 'transactions_quarantine');
