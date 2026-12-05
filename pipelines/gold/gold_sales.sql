-- pipelines/gold/gold_sales.sql
-- Gold: a star schema for sales (D024), part 1 on 1 Dec, dimensions for product and customer added on 5 Dec (D027).
-- Hand-written, not generated: Gold applies business definitions,
-- not data quality rules. Reads only from Silver and the Silver reference tables.
-- Pipeline settings: serverless; default catalog retail, default schema gold; run after silver_transactions.
-- Run as an identity in retail_all_regions (the row filter on Gold tables applies to readers, not to the build).
--
-- Grain
--   dim_date           one row per calendar date (from ref_trading_calendar)
--   dim_country        one row per country code (from ref_country)
--   product_description_alias  one row per product code and description variant, with counts and dates (F036)
--   dim_product        one row per product code and version: type 2 history of the description (D027)
--   dim_customer       one row per customer key: home country, first and last purchase (type 1, D027)
--   fact_sales         one row per Silver line that is a product, discount or postage line, stock movements excluded
--   daily_sales        one row per business date and source country: the sales measures in D024
--   daily_other_lines  one row per business date, source country and excluded line type, so Gold reconciles to Silver
--
-- Fact and daily tables carry the row filter by country from creation, because analysts can read the gold schema (D016).

-- 1. Date dimension
CREATE OR REFRESH MATERIALIZED VIEW retail.gold.dim_date
COMMENT 'One row per calendar date, 1 Dec 2009 to 31 Dec 2011, with trading-day status from the trading calendar (D018). Owner retail_data_owners; steward retail_data_stewards'
AS SELECT
  CAST(date_format(business_date, 'yyyyMMdd') AS INT) AS date_key,
  business_date,
  year(business_date)                                 AS year,
  quarter(business_date)                              AS quarter,
  month(business_date)                                AS month,
  date_format(business_date, 'MMMM')                  AS month_name,
  weekofyear(business_date)                           AS iso_week,
  dayofweek(business_date)                            AS day_of_week,
  day_name,
  is_trading_day,
  non_trading_reason,
  holiday_name
FROM retail.silver.ref_trading_calendar;

-- 2. Country dimension
CREATE OR REFRESH MATERIALIZED VIEW retail.gold.dim_country
COMMENT 'One row per country code, from the country reference table (D019). Regions, the EU and unknown keep their own codes and are flagged. Owner retail_data_owners; steward retail_data_stewards'
AS SELECT
  country_code,
  country_name,
  code_type,
  is_iso_3166,
  is_domestic
FROM retail.silver.ref_country
GROUP BY ALL;

-- 3. Product: description variants, then a type 2 history of the description (D027, F036)
-- Descriptions from stock movements are excluded: they hold adjustment notes, not product names (F014).
-- Normalised as in profiling: trimmed, internal spaces collapsed, upper case (F024).
CREATE OR REFRESH MATERIALIZED VIEW retail.gold.product_description_alias
COMMENT 'Every description variant seen for each product, discount or postage code on sales-relevant lines, normalised (trimmed, single spaces, upper case), with line counts and first and last dates. Input for steward clean-up of product names (F036). Owner retail_data_owners; steward retail_data_stewards'
AS SELECT
  stock_code,
  upper(regexp_replace(trim(description), ' +', ' '))                       AS description,
  COUNT(*)                                                                   AS lines,
  SUM(CASE WHEN invoice_type = 'sale' AND price > 0 THEN 1 ELSE 0 END)       AS sale_lines,
  MIN(business_date)                                                         AS first_seen,
  MAX(business_date)                                                         AS last_seen
FROM retail.silver.transactions
WHERE NOT is_stock_movement
  AND line_type IN ('product', 'discount', 'postage')
  AND description IS NOT NULL
GROUP BY ALL;

-- The change signal: the most frequent description per code per month on sale lines with a price (ties: the latest).
-- Profiling (sql/21 D4): 437 changes and 8 flipping codes, against 4,931 changes and 420 flipping codes line by line.
CREATE TEMPORARY VIEW product_monthly_description AS
SELECT stock_code, month, description
FROM (
  SELECT stock_code, month, description,
         ROW_NUMBER() OVER (PARTITION BY stock_code, month ORDER BY lines DESC, last_seen DESC) AS rn
  FROM (
    SELECT stock_code,
           date_trunc('month', invoice_ts)                       AS month,
           upper(regexp_replace(trim(description), ' +', ' '))   AS description,
           COUNT(*)                                              AS lines,
           MAX(invoice_ts)                                       AS last_seen
    FROM retail.silver.transactions
    WHERE NOT is_stock_movement
      AND line_type IN ('product', 'discount', 'postage')
      AND invoice_type = 'sale' AND price > 0
      AND description IS NOT NULL
    GROUP BY ALL
  )
)
WHERE rn = 1;

CREATE OR REFRESH MATERIALIZED VIEW retail.gold.dim_product
COMMENT 'One row per product code and version. A new version starts when the most frequent description on sale lines in a month changes (D027). The first version is valid from 1 Dec 2009 so every fact line finds a version; the current version runs to 9999-12-31. Codes with no priced sale line get one version from their most frequent description on any line. product_key is a stable hash of code and version. Owner retail_data_owners; steward retail_data_stewards'
AS
WITH codes AS (
  SELECT stock_code, MIN(line_type) AS line_type
  FROM retail.silver.transactions
  WHERE NOT is_stock_movement AND line_type IN ('product', 'discount', 'postage')
  GROUP BY stock_code
),
changes AS (
  SELECT stock_code, month, description,
         LAG(description) OVER (PARTITION BY stock_code ORDER BY month) AS prev_description
  FROM product_monthly_description
),
starts AS (
  SELECT stock_code, month, description, 'monthly_sales' AS description_basis
  FROM changes
  WHERE prev_description IS NULL OR description <> prev_description
),
fallback AS (
  SELECT c.stock_code, CAST(NULL AS TIMESTAMP) AS month,
         max_by(a.description, a.lines)                                 AS description,
         CASE WHEN COUNT(a.description) > 0 THEN 'all_lines' ELSE 'none' END AS description_basis
  FROM codes c
  LEFT JOIN retail.gold.product_description_alias a ON a.stock_code = c.stock_code
  WHERE NOT EXISTS (SELECT 1 FROM starts s WHERE s.stock_code = c.stock_code)
  GROUP BY c.stock_code
),
versions AS (
  SELECT stock_code, month, description, description_basis,
         ROW_NUMBER() OVER (PARTITION BY stock_code ORDER BY month NULLS FIRST) AS version_number
  FROM (SELECT * FROM starts UNION ALL SELECT * FROM fallback)
),
dated AS (
  SELECT *,
         CASE WHEN version_number = 1 THEN DATE'2009-12-01' ELSE CAST(month AS DATE) END AS valid_from
  FROM versions
)
SELECT
  xxhash64(d.stock_code, d.version_number)                                        AS product_key,
  d.stock_code,
  d.version_number,
  d.description,
  d.description_basis,
  c.line_type,
  coalesce(r.needs_review, false)                                                 AS line_type_needs_review,
  d.valid_from,
  coalesce(date_sub(LEAD(d.valid_from) OVER (PARTITION BY d.stock_code ORDER BY d.version_number), 1),
           DATE'9999-12-31')                                                      AS valid_to,
  LEAD(d.valid_from) OVER (PARTITION BY d.stock_code ORDER BY d.version_number) IS NULL AS is_current
FROM dated d
JOIN codes c ON c.stock_code = d.stock_code
LEFT JOIN retail.silver.ref_stock_code r ON r.stock_code = d.stock_code;

-- 4. Customer: one row per surrogate key, type 1 (D027). 13 of 5,940 customers buy from two countries (sql/21 C1),
-- too few for history: home country is the one with most lines (ties: the latest), and multi_country flags them.
-- Row filter on the home country, so a regional analyst sees only that region's customers (D016).
CREATE OR REFRESH MATERIALIZED VIEW retail.gold.dim_customer
COMMENT 'One row per customer surrogate key (D010): home country (most lines, ties to the latest), a multi-country flag, first and last purchase dates and sale invoice count. No personal data. Row filter by home country. Owner retail_data_owners; steward retail_data_stewards'
WITH ROW FILTER retail.governance.filter_country ON (home_country)
AS
WITH by_country AS (
  SELECT customer_key, country_code, country,
         COUNT(*)          AS lines,
         MAX(invoice_ts)   AS last_seen
  FROM retail.silver.transactions
  WHERE customer_key IS NOT NULL
  GROUP BY ALL
),
ranked AS (
  SELECT *,
         ROW_NUMBER() OVER (PARTITION BY customer_key ORDER BY lines DESC, last_seen DESC) AS rn,
         size(collect_set(country_code) OVER (PARTITION BY customer_key))                  AS countries
  FROM by_country
),
activity AS (
  SELECT customer_key,
         MIN(CASE WHEN invoice_type = 'sale' THEN business_date END)     AS first_purchase_date,
         MAX(CASE WHEN invoice_type = 'sale' THEN business_date END)     AS last_purchase_date,
         COUNT(DISTINCT CASE WHEN invoice_type = 'sale' THEN invoice END) AS sale_invoices
  FROM retail.silver.transactions
  WHERE customer_key IS NOT NULL
  GROUP BY customer_key
)
SELECT
  r.customer_key,
  r.country_code       AS home_country_code,
  r.country            AS home_country,
  r.countries > 1      AS multi_country,
  a.first_purchase_date,
  a.last_purchase_date,
  a.sale_invoices
FROM ranked r
JOIN activity a ON a.customer_key = r.customer_key
WHERE r.rn = 1;

-- 5. Sales fact: one row per sales-relevant Silver line, with each D024 measure as its own column
CREATE OR REFRESH MATERIALIZED VIEW retail.gold.fact_sales
COMMENT 'One row per product, discount or postage line in Silver, stock movements excluded. Measures follow D024: net_sales = gross_sales + returns + discounts; shipping_income is outside net sales. Customer by surrogate key only. Row filter by country. Owner retail_data_owners; steward retail_data_stewards'
WITH ROW FILTER retail.governance.filter_country ON (country)
AS SELECT
  p.product_key,
  invoice,
  invoice_type,
  CAST(date_format(business_date, 'yyyyMMdd') AS INT)                                   AS date_key,
  business_date,
  invoice_ts,
  country_code,
  country,
  customer_key,
  has_customer,
  stock_code,
  line_type,
  quantity,
  price,
  line_value,
  is_free_item,
  CASE WHEN line_type = 'product' AND invoice_type = 'sale'         THEN line_value ELSE 0 END AS gross_sales,
  CASE WHEN line_type = 'product' AND invoice_type = 'cancellation' THEN line_value ELSE 0 END AS returns,
  CASE WHEN line_type = 'discount'                                  THEN line_value ELSE 0 END AS discounts,
  CASE WHEN line_type IN ('product', 'discount')
        AND invoice_type IN ('sale', 'cancellation')                THEN line_value ELSE 0 END AS net_sales,
  CASE WHEN line_type = 'postage'                                   THEN line_value ELSE 0 END AS shipping_income,
  CASE WHEN line_type = 'product' AND invoice_type = 'sale'         THEN quantity   ELSE 0 END AS units_sold,
  CASE WHEN line_type = 'product' AND invoice_type = 'cancellation' THEN -quantity  ELSE 0 END AS units_returned
FROM retail.silver.transactions t
LEFT JOIN (SELECT product_key, stock_code AS product_code, valid_from, valid_to FROM retail.gold.dim_product) p
  ON  p.product_code = t.stock_code
  AND t.business_date BETWEEN p.valid_from AND p.valid_to
WHERE NOT t.is_stock_movement
  AND t.line_type IN ('product', 'discount', 'postage');

-- 6. Daily sales by country: the certified product for reporting
CREATE OR REFRESH MATERIALIZED VIEW retail.gold.daily_sales
COMMENT 'Daily sales by business date and transaction country, D024 measures. Reconciles to Silver to the penny together with daily_other_lines. Row filter by country. Owner retail_data_owners; steward retail_data_stewards'
WITH ROW FILTER retail.governance.filter_country ON (country)
AS SELECT
  business_date,
  date_key,
  country_code,
  country,
  SUM(gross_sales)                                                        AS gross_sales,
  SUM(returns)                                                            AS returns,
  SUM(discounts)                                                          AS discounts,
  SUM(net_sales)                                                          AS net_sales,
  SUM(shipping_income)                                                    AS shipping_income,
  SUM(units_sold)                                                         AS units_sold,
  SUM(units_returned)                                                     AS units_returned,
  COUNT(DISTINCT CASE WHEN invoice_type = 'sale' THEN invoice END)        AS sale_invoices,
  COUNT(DISTINCT CASE WHEN invoice_type = 'sale' AND has_customer
                      THEN customer_key END)                              AS known_customers,
  COUNT(*)                                                                AS fact_lines
FROM retail.gold.fact_sales
GROUP BY business_date, date_key, country_code, country;

-- 7. Everything that is not sales, by day and line type: fees, bad debt, adjustments, manual, samples, vouchers
CREATE OR REFRESH MATERIALIZED VIEW retail.gold.daily_other_lines
COMMENT 'Daily value of Silver lines that are never sales (D024): fee, bad_debt, adjustment, manual, sample, voucher. Manual is pending a business definition. With daily_sales, every pound in Silver lands in Gold. Row filter by country. Owner retail_data_owners; steward retail_data_stewards'
WITH ROW FILTER retail.governance.filter_country ON (country)
AS SELECT
  business_date,
  CAST(date_format(business_date, 'yyyyMMdd') AS INT) AS date_key,
  country_code,
  country,
  line_type,
  COUNT(*)                                            AS lines,
  SUM(line_value)                                     AS line_value
FROM retail.silver.transactions
WHERE NOT is_stock_movement
  AND line_type NOT IN ('product', 'discount', 'postage')
GROUP BY ALL;
