-- 18_silver_ref_stock_movement_reason.sql
-- D023: write-offs and stock coming in are both stock movements, so the reason table covers both directions.
-- Rename keeps the data, owner, tags, constraints and history of ref_writeoff_reason (sql/15).

--Step 1: rename and re-describe (run once)
ALTER TABLE retail.silver.ref_writeoff_reason RENAME TO retail.silver.ref_stock_movement_reason;
COMMENT ON TABLE retail.silver.ref_stock_movement_reason IS
  'Maps free-text reasons on stock movement lines (price 0, no customer, either direction) to a controlled reason code (F021, D021, D023). Text not found here is kept in Silver as unmapped and reported for review. Owned by retail_data_stewards';

--Step 2: reasons seen on stock coming in that were not yet mapped. check, adjustment, ?, amazon are already in the table
INSERT INTO retail.silver.ref_stock_movement_reason (reason_text, reason_code, is_tentative, mapping_note)
VALUES ('found', 'count_correction', false, 'Stock found, booked back in (D023)');

--Step 3: evidence
-- 3a. The table under its new name, with owner and tags carried over
SELECT table_name, table_owner, comment FROM retail.information_schema.tables
WHERE table_schema = 'silver' AND table_name = 'ref_stock_movement_reason';
SELECT tag_name, tag_value FROM retail.information_schema.table_tags
WHERE schema_name = 'silver' AND table_name = 'ref_stock_movement_reason';

-- 3b. Unique key (target: 0 rows) and size (expect 208)
SELECT reason_text, COUNT(*) AS copies FROM retail.silver.ref_stock_movement_reason GROUP BY reason_text HAVING COUNT(*) > 1;
SELECT COUNT(*) AS reasons FROM retail.silver.ref_stock_movement_reason;
