-- 26_bronze_stream_cdc_evidence.sql
-- Governance for the streaming Bronze and the AUTO CDC comparison (plan, 10 Dec, parts 1 to 3).
-- Run each step with Run selected, in order, as yourself. Do not run the whole file.

-- Step 1. Pipeline-built tables are owned by the pipeline owner (a person on Free Edition): record the
-- ownership exceptions, as for silver and gold (sql/19), then rerun CTL_OWNERSHIP_NO_PERSON (sql/07): expect 0 rows.
INSERT INTO retail.dq.control_exceptions VALUES
 ('CTL_OWNERSHIP_NO_PERSON', 'bronze.transactions_stream',       'Built by pipeline bronze_stream; owner follows the pipeline owner. Service principal owner to be tested with the CI identity', 'retail_data_stewards', current_date(), date_add(current_date(), 30)),
 ('CTL_OWNERSHIP_NO_PERSON', 'silver.product_description_events', 'Same as bronze.transactions_stream', 'retail_data_stewards', current_date(), date_add(current_date(), 30)),
 ('CTL_OWNERSHIP_NO_PERSON', 'gold.dim_product_cdc',              'Same as bronze.transactions_stream', 'retail_data_stewards', current_date(), date_add(current_date(), 30));

-- Step 1b (found 13 Dec): the Gold part 2 tables from 5 Dec were never given ownership exceptions (sql/22 missed
-- the step sql/19 had), so CTL_OWNERSHIP_NO_PERSON listed them. Record them the same way, then rerun the control: expect 0 rows.
INSERT INTO retail.dq.control_exceptions VALUES
 ('CTL_OWNERSHIP_NO_PERSON', 'gold.dim_product',               'Built by pipeline gold_sales; owner follows the pipeline owner. Service principal owner to be tested with the CI identity', 'retail_data_stewards', current_date(), date_add(current_date(), 30)),
 ('CTL_OWNERSHIP_NO_PERSON', 'gold.product_description_alias', 'Same as gold.dim_product', 'retail_data_stewards', current_date(), date_add(current_date(), 30)),
 ('CTL_OWNERSHIP_NO_PERSON', 'gold.dim_customer',              'Same as gold.dim_product', 'retail_data_stewards', current_date(), date_add(current_date(), 30));

-- Step 2. Owner and steward tags, then rerun CTL_TAG_VOCABULARY (sql/08): expect 0 rows
ALTER STREAMING TABLE retail.bronze.transactions_stream        SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');
ALTER STREAMING TABLE retail.silver.product_description_events SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');
ALTER STREAMING TABLE retail.gold.dim_product_cdc              SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');

-- Step 3. Who can read them: dim_product_cdc is comparison only, so no analyst grant (D025: named grants only).
SELECT table_schema, table_name, grantee, privilege_type, inherited_from
FROM system.information_schema.table_privileges
WHERE table_catalog = 'retail'
  AND table_name IN ('transactions_stream', 'product_description_events', 'dim_product_cdc')
ORDER BY table_name, grantee;

-- Step 4. The events: how many lines, codes and distinct descriptions
SELECT COUNT(*) AS events, COUNT(DISTINCT stock_code) AS codes,
       COUNT(DISTINCT stock_code, description) AS code_description_pairs,
       MIN(invoice_ts) AS first_event, MAX(invoice_ts) AS last_event
FROM retail.silver.product_description_events;

-- Step 5. AUTO CDC result: versions, codes with history, current rows. SCD type 2 adds __START_AT and __END_AT;
-- the current version has __END_AT NULL.
SELECT COUNT(*)                                   AS versions,
       COUNT(DISTINCT stock_code)                 AS codes,
       COUNT(*) - COUNT(DISTINCT stock_code)      AS changes,
       COUNT_IF(__END_AT IS NULL)                 AS current_rows
FROM retail.gold.dim_product_cdc;

-- Step 6. Check AUTO CDC against the same count done by hand: a change is a line whose description differs
-- from the code's previous line, in the same order AUTO CDC used. Expect changes here = changes in step 5.
SELECT COUNT_IF(prev IS NOT NULL AND prev <> description) AS changes_by_hand
FROM (SELECT stock_code, description,
             LAG(description) OVER (PARTITION BY stock_code ORDER BY invoice_ts, invoice, description) AS prev
      FROM retail.silver.product_description_events);

-- Step 7. Side by side with dim_product (window functions, monthly signal, D027)
SELECT 'dim_product (monthly signal)' AS build, COUNT(*) AS versions, COUNT(DISTINCT stock_code) AS codes,
       COUNT(*) - COUNT(DISTINCT stock_code) AS changes,
       COUNT(DISTINCT CASE WHEN version_number > 1 THEN stock_code END) AS codes_with_history
FROM retail.gold.dim_product
UNION ALL
SELECT 'dim_product_cdc (every line)', COUNT(*), COUNT(DISTINCT stock_code),
       COUNT(*) - COUNT(DISTINCT stock_code),
       COUNT(DISTINCT CASE WHEN __END_AT IS NOT NULL THEN stock_code END)
FROM retail.gold.dim_product_cdc;

-- Step 8. One code that flips: its versions in both builds (pick a code from step 7's busiest codes)
SELECT stock_code, COUNT(*) AS cdc_versions
FROM retail.gold.dim_product_cdc GROUP BY stock_code ORDER BY cdc_versions DESC LIMIT 10;

-- Then, with one of those codes:
-- SELECT stock_code, description, __START_AT, __END_AT FROM retail.gold.dim_product_cdc WHERE stock_code = '<code>' ORDER BY __START_AT;
-- SELECT stock_code, version_number, description, valid_from, valid_to FROM retail.gold.dim_product WHERE stock_code = '<code>' ORDER BY version_number;
