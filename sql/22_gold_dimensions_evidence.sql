-- 22_gold_dimensions_evidence.sql
-- Evidence for Gold part 2: dim_product (type 2 history of the description), product_description_alias and
-- dim_customer (D027). Run after the gold_sales pipeline, as yourself in the role groups. Run each check with
-- Run selected; targets are in the comments. Then grants and tags (steps 2 and 3).

-- Step 1. Evidence

-- P1. The fact is unchanged by the product join, and every fact line finds exactly one product version.
-- Targets: fact_lines 1,025,277 (as G1b on 1 Dec); without_product 0.
SELECT COUNT(*)                                             AS fact_lines,
       COUNT(*) - COUNT(product_key)                        AS without_product
FROM retail.gold.fact_sales;

-- P2. Validity dates: every code starts on 1 Dec 2009, versions meet with no gap or overlap,
-- exactly one current version per code, product_key unique. Target: 0 rows each.
SELECT stock_code, version_number, valid_from, prev_valid_to
FROM (SELECT stock_code, version_number, valid_from,
             LAG(valid_to) OVER (PARTITION BY stock_code ORDER BY version_number) AS prev_valid_to
      FROM retail.gold.dim_product)
WHERE (version_number = 1 AND valid_from <> DATE'2009-12-01')
   OR (version_number > 1 AND valid_from <> date_add(prev_valid_to, 1));

SELECT stock_code FROM retail.gold.dim_product
GROUP BY stock_code HAVING SUM(CASE WHEN is_current THEN 1 ELSE 0 END) <> 1;

SELECT product_key FROM retail.gold.dim_product GROUP BY product_key HAVING COUNT(*) > 1;

-- P3. Size of the history, by line type and basis. For products, changes should be close to profiling D4 (437).
SELECT line_type, description_basis,
       COUNT(DISTINCT stock_code)                            AS codes,
       COUNT(*)                                              AS versions,
       SUM(CASE WHEN version_number > 1 THEN 1 ELSE 0 END)   AS changes
FROM retail.gold.dim_product
GROUP BY line_type, description_basis
ORDER BY line_type, description_basis;

-- P4. One real change, to read: 22952 (72 cake cases, then 60)
SELECT stock_code, version_number, description, valid_from, valid_to, is_current
FROM retail.gold.dim_product
WHERE stock_code = '22952'
ORDER BY version_number;

-- P5. Description variants kept for stewards (F036)
SELECT COUNT(*)                                              AS variants,
       COUNT(DISTINCT stock_code)                            AS codes,
       COUNT(DISTINCT CASE WHEN n > 1 THEN stock_code END)   AS codes_with_variants
FROM (SELECT stock_code, COUNT(*) OVER (PARTITION BY stock_code) AS n
      FROM retail.gold.product_description_alias);

-- C1. Customers: one row per key; 13 multi-country (profiling C1); every customer in the fact is in the dimension.
-- Targets: customers = distinct keys in Silver; multi_country 13; duplicate_keys 0; fact_keys_missing 0.
SELECT (SELECT COUNT(*) FROM retail.gold.dim_customer)                                      AS customers,
       (SELECT COUNT(DISTINCT customer_key) FROM retail.silver.transactions
         WHERE customer_key IS NOT NULL)                                                     AS silver_keys,
       (SELECT COUNT(*) FROM retail.gold.dim_customer WHERE multi_country)                   AS multi_country,
       (SELECT COUNT(*) - COUNT(DISTINCT customer_key) FROM retail.gold.dim_customer)        AS duplicate_keys,
       (SELECT COUNT(DISTINCT f.customer_key) FROM retail.gold.fact_sales f
         LEFT ANTI JOIN retail.gold.dim_customer c ON c.customer_key = f.customer_key
         WHERE f.customer_key IS NOT NULL)                                                   AS fact_keys_missing;

-- Step 2. Named grants for analysts (D025): new Gold tables are not readable until granted
GRANT SELECT ON TABLE retail.gold.dim_product               TO `retail_data_analysts`;
GRANT SELECT ON TABLE retail.gold.dim_customer              TO `retail_data_analysts`;   -- row filter by home country
GRANT SELECT ON TABLE retail.gold.product_description_alias TO `retail_data_analysts`;

-- Check: analysts hold SELECT on exactly the eight named Gold tables, none inherited. Target: 8 rows, inherited_from NONE.
SELECT table_name, privilege_type, inherited_from
FROM retail.information_schema.table_privileges
WHERE table_schema = 'gold' AND grantee = 'retail_data_analysts'
ORDER BY table_name;

-- Step 3. Owner and steward tags, then rerun CTL_TAG_VOCABULARY (sql/08): expect 0 rows
ALTER MATERIALIZED VIEW retail.gold.dim_product               SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');
ALTER MATERIALIZED VIEW retail.gold.dim_customer              SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');
ALTER MATERIALIZED VIEW retail.gold.product_description_alias SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');
