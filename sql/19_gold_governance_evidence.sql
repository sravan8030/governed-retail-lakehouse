-- 19_gold_governance_evidence.sql
-- Gold part 1: governance and evidence for the gold_sales pipeline (D024).
-- Run as a member of retail_all_regions (Gold fact and daily tables are filtered by country for everyone else).

--Step 1 (before the first Gold run): approve the certified tag
INSERT INTO retail.governance.tag_vocabulary VALUES
 ('certified', 'true', 'Gold product meets the certification criteria: named owner and steward, description, row filter, reconciled to Silver');

--Step 2 (after the run): ownership exceptions for pipeline-built tables.
-- A pipeline's tables are owned by the pipeline owner (a person on Free Edition), so CTL_OWNERSHIP_NO_PERSON lists them.
-- Recorded until a service principal can own the pipelines (test on 16 Dec, CI identity).
INSERT INTO retail.dq.control_exceptions VALUES
 ('CTL_OWNERSHIP_NO_PERSON', 'silver.transactions',         'Built by pipeline silver_transactions; owner follows the pipeline owner. Service principal owner to be tested with the CI identity', 'retail_data_stewards', current_date(), date_add(current_date(), 30)),
 ('CTL_OWNERSHIP_NO_PERSON', 'dq.transactions_quarantine',  'Same as silver.transactions', 'retail_data_stewards', current_date(), date_add(current_date(), 30)),
 ('CTL_OWNERSHIP_NO_PERSON', 'gold.dim_date',               'Built by pipeline gold_sales; owner follows the pipeline owner. Service principal owner to be tested with the CI identity', 'retail_data_stewards', current_date(), date_add(current_date(), 30)),
 ('CTL_OWNERSHIP_NO_PERSON', 'gold.dim_country',            'Same as gold.dim_date', 'retail_data_stewards', current_date(), date_add(current_date(), 30)),
 ('CTL_OWNERSHIP_NO_PERSON', 'gold.fact_sales',             'Same as gold.dim_date', 'retail_data_stewards', current_date(), date_add(current_date(), 30)),
 ('CTL_OWNERSHIP_NO_PERSON', 'gold.daily_sales',            'Same as gold.dim_date', 'retail_data_stewards', current_date(), date_add(current_date(), 30)),
 ('CTL_OWNERSHIP_NO_PERSON', 'gold.daily_other_lines',      'Same as gold.dim_date', 'retail_data_stewards', current_date(), date_add(current_date(), 30));
-- Then rerun CTL_OWNERSHIP_NO_PERSON (sql/07): expect 0 rows

--Clean up the test leftovers. Check Jobs & Pipelines. If the test pipeline is still there, delete it. If it's already gone, drop the tables directly
--DROP MATERIALIZED VIEW IF EXISTS retail.silver.zz_smoke_country;
--DROP MATERIALIZED VIEW IF EXISTS retail.dq.zz_smoke_count;
--DROP MATERIALIZED VIEW IF EXISTS retail.dq.zz_smoke_bronze;


--Step 3: evidence
-- G1. Every pound in Silver lands in Gold (target: difference 0).
-- Stock movements are priced at 0, so they carry no value.
SELECT s.silver_value, f.fact_value, o.other_value,
       s.silver_value - f.fact_value - o.other_value AS value_difference
FROM (SELECT SUM(line_value) AS silver_value FROM retail.silver.transactions) s,
     (SELECT SUM(line_value) AS fact_value   FROM retail.gold.fact_sales) f,
     (SELECT SUM(line_value) AS other_value  FROM retail.gold.daily_other_lines) o;

-- G1b. Every Silver line lands in Gold (target: unaccounted 0). G1 cannot see stock movements, priced at 0.
-- 1 Dec 2026: 1,033,019 = 1,025,277 fact + 1,799 other + 5,943 stock movements (3,393 out + 2,550 in, D023).
SELECT s.n AS silver_lines, f.n AS fact_lines, o.n AS other_lines, m.n AS stock_movements,
       s.n - f.n - o.n - m.n AS unaccounted
FROM (SELECT COUNT(*) AS n FROM retail.silver.transactions) s,
     (SELECT COUNT(*) AS n FROM retail.gold.fact_sales) f,
     (SELECT SUM(lines) AS n FROM retail.gold.daily_other_lines) o,
     (SELECT COUNT(*) AS n FROM retail.silver.transactions WHERE is_stock_movement) m;

-- G2. Inside the fact, the measures account for every line value (target: difference 0)
SELECT SUM(line_value) AS fact_value,
       SUM(net_sales) + SUM(shipping_income) AS net_plus_shipping,
       SUM(line_value) - SUM(net_sales) - SUM(shipping_income) AS difference
FROM retail.gold.fact_sales;

-- G3. Daily sales equal the fact they summarise (target: all differences 0)
SELECT f.net - d.net AS net_diff, f.gross - d.gross AS gross_diff, f.lines - d.lines AS lines_diff
FROM (SELECT SUM(net_sales) AS net, SUM(gross_sales) AS gross, COUNT(*) AS lines FROM retail.gold.fact_sales) f,
     (SELECT SUM(net_sales) AS net, SUM(gross_sales) AS gross, SUM(fact_lines) AS lines FROM retail.gold.daily_sales) d;

-- G4. The headline figures (D024). Compare gross with Silver's product total (18.93M includes returns)
SELECT SUM(gross_sales) AS gross_sales, SUM(returns) AS returns, SUM(discounts) AS discounts,
       SUM(net_sales) AS net_sales, SUM(shipping_income) AS shipping_income,
       SUM(units_sold) AS units_sold, SUM(units_returned) AS units_returned
FROM retail.gold.fact_sales;

SELECT line_type, SUM(lines) AS lines, SUM(line_value) AS line_value
FROM retail.gold.daily_other_lines
GROUP BY line_type
ORDER BY line_value;

-- G5. Dimensions join cleanly (target: 0 rows each)
SELECT DISTINCT f.date_key    FROM retail.gold.fact_sales f LEFT ANTI JOIN retail.gold.dim_date d    ON d.date_key = f.date_key;
SELECT DISTINCT f.country_code FROM retail.gold.fact_sales f LEFT ANTI JOIN retail.gold.dim_country c ON c.country_code = f.country_code;
SELECT date_key, COUNT(*) FROM retail.gold.dim_date GROUP BY date_key HAVING COUNT(*) > 1;
SELECT country_code, COUNT(*) FROM retail.gold.dim_country GROUP BY country_code HAVING COUNT(*) > 1;

-- G6. Row filter is attached to the three filtered tables (expect 3 rows)
SELECT *
FROM retail.information_schema.row_filters
WHERE table_schema = 'gold';

-- G7. Row filter works for readers. As retail_all_regions: 43 countries. Then, as an analyst only
-- (the 24 Nov test: remove yourself from the three role groups, wait a minute, rerun): United Kingdom only.
SELECT is_account_group_member('retail_all_regions') AS all_regions,
       COUNT(DISTINCT country) AS countries, SUM(net_sales) AS net_sales
FROM retail.gold.daily_sales;

-- G8. Pipeline internals in gold cannot be read around the row filter. Analysts have SELECT on the gold schema, and the
-- Gold pipeline creates backing tables there. List them (as yourself), then, as an analyst only (same test as G7),
-- query one directly. Expect a permission error. If it returns rows, revoke the schema-level SELECT and grant
-- SELECT on the five Gold tables individually instead.
SELECT table_name, table_type
FROM retail.information_schema.tables
WHERE table_schema = 'gold'
  AND (startswith(table_name, '__materialization_mat_') OR startswith(table_name, 'event_log_'));
-- As an analyst only, with one name from the list above:
-- SELECT COUNT(DISTINCT country) FROM retail.gold.<__materialization_mat_..._daily_sales_1>;

--Step 4 (only when G1 to G8 pass): tags, then certification of the reporting product
ALTER MATERIALIZED VIEW retail.gold.dim_date          SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');
ALTER MATERIALIZED VIEW retail.gold.dim_country       SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');
ALTER MATERIALIZED VIEW retail.gold.fact_sales        SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');
ALTER MATERIALIZED VIEW retail.gold.daily_other_lines SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');
ALTER MATERIALIZED VIEW retail.gold.daily_sales       SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');

-- step 4: confirmation;
SELECT table_name, tag_name, tag_value
FROM retail.information_schema.table_tags
WHERE schema_name = 'gold'
ORDER BY table_name, tag_name;

-- Certification is held (1 Dec 2026): G7 could not be proven as a true analyst, because the tester is also the
-- pipeline owner (F032). Certify only after G7 passes under a non-personal pipeline owner (plan, 16 Dec):
-- ALTER MATERIALIZED VIEW retail.gold.daily_sales SET TAGS ('certified' = 'true');
-- Then rerun CTL_TAG_VOCABULARY (sql/08): expect 0 rows
