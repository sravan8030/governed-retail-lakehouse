-- pipelines/bronze_stream/product_description_cdc.sql
-- AUTO CDC comparison for the product description history (plan, 10 Dec, part 3; D027).
-- Second file of the pipeline bronze_stream: it needs a streaming source, and transactions_stream is one.
--
-- 1. Change events: one row per priced sale line of a product, discount or postage code, with the description
--    normalised exactly as gold_sales.sql does (trim, single spaces, upper case). Same filters as dim_product's signal.
-- 2. AUTO CDC keeps a type 2 history: a new version each time a code's description changes, in invoice-time order.
--
-- What this tests: dim_product (D027) starts a version only when the month's most frequent description changes.
-- AUTO CDC on line-level events starts one every time consecutive lines differ. Profiling (sql/21) predicts thousands
-- of versions here against 437 changes there, because two spellings are in use at the same time (F036).

CREATE OR REFRESH STREAMING TABLE retail.silver.product_description_events
COMMENT 'Change events for the AUTO CDC comparison with dim_product (D027): one row per priced sale line of a product, discount or postage code, with its normalised description and invoice time, from the streaming Bronze. Owner retail_data_owners; steward retail_data_stewards'
AS SELECT
  upper(trim(t.stock_code))                                         AS stock_code,
  upper(regexp_replace(trim(t.description), ' +', ' '))             AS description,
  try_to_timestamp(t.invoice_date, 'yyyy-MM-dd HH:mm:ss')           AS invoice_ts,
  t.invoice,
  t._source_file
FROM STREAM(transactions_stream) t
LEFT JOIN retail.silver.ref_stock_code rs
       ON rs.stock_code = upper(trim(t.stock_code))
WHERE t.invoice RLIKE '^[0-9]{6}$'                                   -- sale invoices only
  AND try_cast(t.price AS DECIMAL(12,4)) > 0                         -- priced lines (stock movements have price 0)
  AND nullif(trim(t.description), '') IS NOT NULL
  AND coalesce(rs.line_type,
               CASE WHEN upper(trim(t.stock_code)) RLIKE '^[0-9]{5}[A-Z]{0,2}$' THEN 'product' END)
      IN ('product', 'discount', 'postage');

CREATE OR REFRESH STREAMING TABLE retail.gold.dim_product_cdc
COMMENT 'Comparison only, not for consumption: type 2 history of the product description built by AUTO CDC from line-level events, one version per change in invoice-time order. Compare with dim_product (D027). Owner retail_data_owners; steward retail_data_stewards';

-- SEQUENCE BY decides which event is newer. Several lines of one invoice share a timestamp, so invoice and
-- description are added to make the order deterministic (otherwise ties are resolved arbitrarily).
CREATE FLOW dim_product_cdc_flow AS AUTO CDC INTO retail.gold.dim_product_cdc
FROM STREAM(retail.silver.product_description_events)
KEYS (stock_code)
SEQUENCE BY STRUCT(invoice_ts, invoice, description)
COLUMNS stock_code, description
STORED AS SCD TYPE 2;
