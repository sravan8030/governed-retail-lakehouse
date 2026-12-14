-- pipelines/silver/silver_transactions.sql
-- GENERATED from rules/silver_transactions.yaml by pgms/generate_silver_pipeline.py. Do not edit by hand.
-- Lakeflow declarative pipeline: Bronze -> staged (typed, classified) -> checked -> Silver or quarantine.
-- Pipeline settings: serverless; default catalog retail, default schema silver.
-- Run as an identity in pii_readers and retail_all_regions (docs/data_protection.md).
-- Before each run: refresh the customer key map (sql/16, step 3).
--
-- Rules (20: 16 error -> quarantine reason, 4 warn -> flag column)
--   R01  error  invalid_invoice        validity     F011
--   R02  error  unknown_stock_code     validity     F012, F020, D020
--   R03  error  test_record            accuracy     F019
--   R04  error  invalid_quantity       validity     F009
--   R05  error  zero_quantity          validity     F009
--   R06  error  sign_inconsistent      consistency  F009, F013
--   R07  error  invalid_price          validity     F010
--   R08  error  negative_price         validity     F010
--   R09  warn   is_free_item           validity     F010, D023
--   R10  warn   price_inconsistent     consistency  F018
--   R11  error  invalid_invoice_date   validity     F015
--   R12  error  date_out_of_range      validity     F015
--   R13  warn   non_trading_day        timeliness   F015, D018
--   R14  error  invalid_customer_id    validity     F006, P11
--   R20  error  unmapped_customer      completeness D010
--   R15  error  unknown_country        validity     F022, D019
--   R16  warn   country_not_iso        validity     F022, D019
--   R17  error  line_value_mismatch    accuracy     definitions.md section 2
--   R18  error  source_overlap         uniqueness   F008
--   R19  error  duplicate_in_file      uniqueness   F008

-- 1. Staged: types, keys and classifications. Nothing is filtered here.
CREATE TEMPORARY VIEW transactions_staged AS
WITH src AS (
  SELECT
    invoice,
    upper(trim(stock_code))                                          AS stock_code,
    nullif(trim(description), '')                                    AS description,
    quantity                                                         AS quantity_raw,
    try_cast(quantity AS INT)                                        AS quantity,
    price                                                            AS price_raw,
    try_cast(price AS DECIMAL(12,4))                                 AS price,
    invoice_date                                                     AS invoice_date_raw,
    try_to_timestamp(invoice_date, 'yyyy-MM-dd HH:mm:ss')            AS invoice_ts,
    customer_id,
    country,
    _source_file                                                     AS source_file,
    ROW_NUMBER() OVER (PARTITION BY _source_file, invoice, stock_code, description, quantity,
                                    invoice_date, price, customer_id, country
                       ORDER BY _source_file)                        AS copy_number
  FROM retail.bronze.transactions
),
typed AS (
  SELECT s.*,
         CASE WHEN invoice RLIKE '^C' THEN 'cancellation'
              WHEN invoice RLIKE '^A' THEN 'bad_debt'
              WHEN invoice RLIKE '^[0-9]' THEN 'sale'
              ELSE 'unknown' END                                     AS invoice_type,
         to_date(invoice_ts)                                         AS business_date,
         CAST(quantity * price AS DECIMAL(18,4))                     AS line_value
  FROM src s
)
SELECT t.*,
       coalesce(rs.line_type,
                CASE WHEN t.stock_code RLIKE '^[0-9]{5}[A-Z]{0,2}$' THEN 'product' END) AS line_type,
       (t.invoice_type = 'sale' AND t.price = 0 AND t.customer_id IS NULL) AS is_stock_movement,
       CASE WHEN t.invoice_type = 'sale' AND t.price = 0 AND t.customer_id IS NULL
            THEN CASE WHEN t.quantity < 0 THEN 'out' WHEN t.quantity > 0 THEN 'in' END END AS stock_direction,
       t.customer_id IS NOT NULL                                     AS has_customer,
       ck.customer_key,
       rc.country_code,
       rc.code_type                                                  AS country_code_type,
       rc.is_domestic,
       cal.is_trading_day,
       rw.reason_code                                                AS movement_reason_lookup
FROM typed t
LEFT JOIN retail.silver.ref_stock_code       rs  ON rs.stock_code     = t.stock_code
LEFT JOIN retail.silver.ref_country          rc  ON rc.source_country = t.country
LEFT JOIN retail.silver.ref_trading_calendar cal ON cal.business_date = t.business_date
LEFT JOIN retail.silver.ref_stock_movement_reason rw ON rw.reason_text = lower(t.description)
LEFT JOIN retail.governance.customer_key_map ck  ON ck.customer_id    = t.customer_id;

-- 2. Checked: every rule as an expectation (pass and fail counts go to the event log),
--    error rules collected into quarantine_reasons, warn rules as flag columns.
CREATE TEMPORARY VIEW transactions_checked (
  CONSTRAINT r01_invoice_format EXPECT (coalesce((invoice RLIKE '^[CA]?[0-9]{6}$'), false)),
  CONSTRAINT r02_stock_code_classified EXPECT (coalesce((line_type IS NOT NULL), false)),
  CONSTRAINT r03_no_test_records EXPECT (coalesce((line_type <> 'test'), false)),
  CONSTRAINT r04_quantity_is_integer EXPECT (coalesce((quantity IS NOT NULL OR quantity_raw IS NULL), false)),
  CONSTRAINT r05_quantity_not_zero EXPECT (coalesce((quantity <> 0), false)),
  CONSTRAINT r06_quantity_sign_matches_invoice EXPECT (coalesce((line_type <> 'product' OR (invoice_type = 'sale' AND (quantity > 0 OR is_stock_movement)) OR (invoice_type = 'cancellation' AND quantity < 0)), false)),
  CONSTRAINT r07_price_is_numeric EXPECT (coalesce((price IS NOT NULL OR price_raw IS NULL), false)),
  CONSTRAINT r08_price_not_negative EXPECT (coalesce((price >= 0 OR line_type = 'bad_debt'), false)),
  CONSTRAINT r09_free_product_line EXPECT (coalesce((NOT (line_type = 'product' AND invoice_type = 'sale' AND price = 0 AND has_customer)), false)),
  CONSTRAINT r10_price_on_one_line EXPECT (coalesce((NOT (invoice = '507637' AND stock_code = '84016')), false)),
  CONSTRAINT r11_invoice_date_parses EXPECT (coalesce((invoice_ts IS NOT NULL), false)),
  CONSTRAINT r12_invoice_date_in_range EXPECT (coalesce((invoice_ts >= TIMESTAMP'2009-12-01 00:00:00' AND invoice_ts < TIMESTAMP'2011-12-10 00:00:00'), false)),
  CONSTRAINT r13_invoice_on_trading_day EXPECT (coalesce((is_trading_day), false)),
  CONSTRAINT r14_customer_id_format EXPECT (coalesce((customer_id IS NULL OR customer_id RLIKE '^[0-9]{5}$'), false)),
  CONSTRAINT r20_customer_has_key EXPECT (coalesce((customer_id IS NULL OR customer_key IS NOT NULL), false)),
  CONSTRAINT r15_country_mapped EXPECT (coalesce((country_code IS NOT NULL), false)),
  CONSTRAINT r16_country_is_a_country EXPECT (coalesce((country_code_type = 'iso_3166_1'), false)),
  CONSTRAINT r17_line_value_equals_quantity_times_price EXPECT (coalesce((line_value = quantity * price), false)),
  CONSTRAINT r18_no_source_overlap EXPECT (coalesce((source_file <> 'online_retail_2009_2010.csv' OR invoice_ts < TIMESTAMP'2010-12-01 00:00:00'), false)),
  CONSTRAINT r19_no_duplicate_in_file EXPECT (coalesce((copy_number = 1), false))
) AS
SELECT s.*,
       filter(array(
      CASE WHEN NOT coalesce((invoice RLIKE '^[CA]?[0-9]{6}$'), false) THEN 'invalid_invoice' END,
      CASE WHEN NOT coalesce((line_type IS NOT NULL), false) THEN 'unknown_stock_code' END,
      CASE WHEN NOT coalesce((line_type <> 'test'), false) THEN 'test_record' END,
      CASE WHEN NOT coalesce((quantity IS NOT NULL OR quantity_raw IS NULL), false) THEN 'invalid_quantity' END,
      CASE WHEN NOT coalesce((quantity <> 0), false) THEN 'zero_quantity' END,
      CASE WHEN NOT coalesce((line_type <> 'product' OR (invoice_type = 'sale' AND (quantity > 0 OR is_stock_movement)) OR (invoice_type = 'cancellation' AND quantity < 0)), false) THEN 'sign_inconsistent' END,
      CASE WHEN NOT coalesce((price IS NOT NULL OR price_raw IS NULL), false) THEN 'invalid_price' END,
      CASE WHEN NOT coalesce((price >= 0 OR line_type = 'bad_debt'), false) THEN 'negative_price' END,
      CASE WHEN NOT coalesce((invoice_ts IS NOT NULL), false) THEN 'invalid_invoice_date' END,
      CASE WHEN NOT coalesce((invoice_ts >= TIMESTAMP'2009-12-01 00:00:00' AND invoice_ts < TIMESTAMP'2011-12-10 00:00:00'), false) THEN 'date_out_of_range' END,
      CASE WHEN NOT coalesce((customer_id IS NULL OR customer_id RLIKE '^[0-9]{5}$'), false) THEN 'invalid_customer_id' END,
      CASE WHEN NOT coalesce((customer_id IS NULL OR customer_key IS NOT NULL), false) THEN 'unmapped_customer' END,
      CASE WHEN NOT coalesce((country_code IS NOT NULL), false) THEN 'unknown_country' END,
      CASE WHEN NOT coalesce((line_value = quantity * price), false) THEN 'line_value_mismatch' END,
      CASE WHEN NOT coalesce((source_file <> 'online_retail_2009_2010.csv' OR invoice_ts < TIMESTAMP'2010-12-01 00:00:00'), false) THEN 'source_overlap' END,
      CASE WHEN NOT coalesce((copy_number = 1), false) THEN 'duplicate_in_file' END
       ), x -> x IS NOT NULL)                                        AS quarantine_reasons,
    NOT coalesce((NOT (line_type = 'product' AND invoice_type = 'sale' AND price = 0 AND has_customer)), false) AS is_free_item,
    NOT coalesce((NOT (invoice = '507637' AND stock_code = '84016')), false) AS price_inconsistent,
    NOT coalesce((is_trading_day), false) AS non_trading_day,
    NOT coalesce((country_code_type = 'iso_3166_1'), false) AS country_not_iso,
       CASE WHEN s.is_stock_movement
            THEN coalesce(s.movement_reason_lookup,
                          CASE WHEN s.description IS NULL THEN 'not_given' ELSE 'unmapped' END)
       END                                                           AS movement_reason_code
FROM transactions_staged s;

-- 3. Silver: rows that passed every error rule. No raw customer ID (customer_key only).
CREATE OR REFRESH MATERIALIZED VIEW retail.silver.transactions
COMMENT 'Typed, classified transaction lines that passed every error rule in rules/silver_transactions.yaml. Grain: one row per source line, duplicates removed. Customer identified by surrogate customer_key only (D010). Owner retail_data_owners; steward retail_data_stewards'
AS SELECT
  invoice,
  invoice_type,
  stock_code,
  line_type,
  description,
  quantity,
  price,
  line_value,
  invoice_ts,
  business_date,
  customer_key,
  has_customer,
  country,
  country_code,
  is_domestic,
  is_stock_movement,
  stock_direction,
  movement_reason_code,
  is_free_item,
  price_inconsistent,
  non_trading_day,
  country_not_iso,
  source_file
FROM transactions_checked
WHERE size(quarantine_reasons) = 0;

-- 4. Quarantine: rows that failed at least one error rule, with every reason. Raw values kept for
--    investigation, except the customer ID: customer_key only, as in Silver.
CREATE OR REFRESH MATERIALIZED VIEW retail.dq.transactions_quarantine
COMMENT 'Bronze lines that failed at least one error rule in rules/silver_transactions.yaml, with all reasons. Investigate, fix at source or in reference data, never edit here. Owner retail_data_stewards'
AS SELECT
  quarantine_reasons,
  quarantine_reasons[0]  AS primary_reason,
  invoice,
  stock_code,
  description,
  quantity_raw,
  price_raw,
  invoice_date_raw,
  customer_key,
  has_customer,
  country,
  invoice_type,
  line_type,
  copy_number,
  source_file
FROM transactions_checked
WHERE size(quarantine_reasons) > 0;
-- hand edit
