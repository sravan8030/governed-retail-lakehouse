-- pipelines/gold/gold_sales.sql
-- Gold, part 1: a star schema for sales (D024). Hand-written, not generated: Gold applies business definitions,
-- not data quality rules. Reads only from Silver and the Silver reference tables.
-- Pipeline settings: serverless; default catalog retail, default schema gold; run after silver_transactions.
-- Run as an identity in retail_all_regions (the row filter on Gold tables applies to readers, not to the build).
--
-- Grain
--   dim_date           one row per calendar date (from ref_trading_calendar)
--   dim_country        one row per country code (from ref_country)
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

-- 3. Sales fact: one row per sales-relevant Silver line, with each D024 measure as its own column
CREATE OR REFRESH MATERIALIZED VIEW retail.gold.fact_sales
COMMENT 'One row per product, discount or postage line in Silver, stock movements excluded. Measures follow D024: net_sales = gross_sales + returns + discounts; shipping_income is outside net sales. Customer by surrogate key only. Row filter by country. Owner retail_data_owners; steward retail_data_stewards'
WITH ROW FILTER retail.governance.filter_country ON (country)
AS SELECT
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
FROM retail.silver.transactions
WHERE NOT is_stock_movement
  AND line_type IN ('product', 'discount', 'postage');

-- 4. Daily sales by country: the certified product for reporting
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

-- 5. Everything that is not sales, by day and line type: fees, bad debt, adjustments, manual, samples, vouchers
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
