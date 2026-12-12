-- pipelines/bronze_stream/bronze_transactions_stream.sql
-- Streaming Bronze fed by Auto Loader from the daily feed (plan, 10 Dec).
-- Root folder of the pipeline bronze_stream (D026). Default catalog retail, schema bronze.
-- Same Bronze principles as D004: every column a STRING, no type inference, nothing dropped.
-- schemaEvolutionMode 'rescue': the table's columns never change by themselves; a column the feed adds,
-- or a value that doesn't fit, lands in _rescued_data as JSON for someone to review.
-- Auto Loader remembers which files it has read (its checkpoint), so each run loads only new files.

CREATE OR REFRESH STREAMING TABLE transactions_stream
COMMENT 'Online Retail II transactions from the daily file feed, exactly as received, loaded incrementally by Auto Loader. Owned by retail_data_engineers'
AS SELECT
  Invoice              AS invoice,
  StockCode            AS stock_code,
  Description          AS description,
  Quantity             AS quantity,
  InvoiceDate          AS invoice_date,
  Price                AS price,
  `Customer ID`        AS customer_id,
  Country              AS country,
  _metadata.file_name  AS _source_file,
  current_timestamp()  AS _loaded_at,
  _rescued_data
FROM STREAM read_files(
  '/Volumes/retail/bronze/landing/feed/',
  format => 'csv',
  header => true,
  inferColumnTypes => false,
  schemaEvolutionMode => 'rescue',
  pathGlobFilter => '*.csv'
);
