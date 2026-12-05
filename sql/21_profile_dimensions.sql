-- 21_profile_dimensions.sql
-- Profiling before Gold part 2: how product descriptions and customer countries change over time.
-- Decides the design of dim_product (type 2 history?) and dim_customer. Read only: no writes.
-- Run each query with Run selected. Descriptions are taken from sales lines only (product, sale, price > 0):
-- stock movements and cancellations carry adjustment notes in the description (F014), not product names.

-- D1. Distinct descriptions per product code, after trimming, collapsing spaces and ignoring case (F024)
WITH s AS (
  SELECT stock_code, upper(regexp_replace(trim(description), ' +', ' ')) AS d
  FROM retail.silver.transactions
  WHERE line_type = 'product' AND invoice_type = 'sale' AND price > 0 AND description IS NOT NULL
)
SELECT n_descriptions, COUNT(*) AS product_codes
FROM (SELECT stock_code, COUNT(DISTINCT d) AS n_descriptions FROM s GROUP BY stock_code)
GROUP BY n_descriptions
ORDER BY n_descriptions;

-- D2. Changes over time: how many versions a type 2 history would create, and how many are flips back
-- (A -> B -> A). changes > distinct descriptions - 1 means the description flips.
WITH s AS (
  SELECT stock_code, upper(regexp_replace(trim(description), ' +', ' ')) AS d, invoice_ts, invoice
  FROM retail.silver.transactions
  WHERE line_type = 'product' AND invoice_type = 'sale' AND price > 0 AND description IS NOT NULL
),
o AS (
  SELECT stock_code, d,
         LAG(d) OVER (PARTITION BY stock_code ORDER BY invoice_ts, invoice) AS prev_d
  FROM s
),
per_code AS (
  SELECT stock_code,
         COUNT(DISTINCT d)                                         AS n_descriptions,
         SUM(CASE WHEN prev_d IS NOT NULL AND d <> prev_d THEN 1 ELSE 0 END) AS changes
  FROM o GROUP BY stock_code
)
SELECT COUNT(*)                                                    AS product_codes,
       SUM(CASE WHEN changes > 0 THEN 1 ELSE 0 END)                AS codes_that_change,
       SUM(changes)                                                AS total_changes,
       SUM(n_descriptions - 1)                                     AS changes_if_no_flips,
       SUM(CASE WHEN changes > n_descriptions - 1 THEN 1 ELSE 0 END) AS codes_that_flip
FROM per_code;

-- D3. The 15 codes with the most changes, with their descriptions, to judge renames versus noise
WITH s AS (
  SELECT stock_code, upper(regexp_replace(trim(description), ' +', ' ')) AS d, invoice_ts, invoice
  FROM retail.silver.transactions
  WHERE line_type = 'product' AND invoice_type = 'sale' AND price > 0 AND description IS NOT NULL
),
o AS (
  SELECT stock_code, d, invoice_ts,
         LAG(d) OVER (PARTITION BY stock_code ORDER BY invoice_ts, invoice) AS prev_d
  FROM s
)
SELECT stock_code,
       SUM(CASE WHEN prev_d IS NOT NULL AND d <> prev_d THEN 1 ELSE 0 END) AS changes,
       array_join(collect_set(d), ' | ')                          AS descriptions
FROM o
GROUP BY stock_code
ORDER BY changes DESC
LIMIT 15;

-- C1. Countries per customer: does a customer's country change?
SELECT n_countries, COUNT(*) AS customers
FROM (SELECT customer_key, COUNT(DISTINCT country_code) AS n_countries
      FROM retail.silver.transactions
      WHERE customer_key IS NOT NULL
      GROUP BY customer_key)
GROUP BY n_countries
ORDER BY n_countries;

-- Results, 5 Dec 2026: D1 4,725 codes: 4,130 with one description, 549 two, 39 three, 7 four.
-- D2 595 codes change; 4,931 changes against 648 if no flips; 420 codes flip. D3: the variants are mostly
-- spellings used side by side (RETROSPOT / RETRO SPOT, DOILEY / DOILY), not renames; a few are real
-- (22952: 72 cake cases, then 60). C1: 5,927 customers in one country, 13 in two.

-- D4. A steadier change signal: the most frequent description per product per month (ties: the latest).
-- A version starts only when that monthly description changes. Compare with D2's 4,931 changes.
WITH s AS (
  SELECT stock_code, upper(regexp_replace(trim(description), ' +', ' ')) AS d,
         date_trunc('month', invoice_ts) AS month, invoice_ts
  FROM retail.silver.transactions
  WHERE line_type = 'product' AND invoice_type = 'sale' AND price > 0 AND description IS NOT NULL
),
monthly AS (
  SELECT stock_code, month, d, COUNT(*) AS lines, MAX(invoice_ts) AS last_seen
  FROM s GROUP BY stock_code, month, d
),
dominant AS (
  SELECT stock_code, month, d
  FROM (SELECT *, ROW_NUMBER() OVER (PARTITION BY stock_code, month ORDER BY lines DESC, last_seen DESC) AS rn
        FROM monthly)
  WHERE rn = 1
),
o AS (
  SELECT stock_code, d, LAG(d) OVER (PARTITION BY stock_code ORDER BY month) AS prev_d FROM dominant
),
per_code AS (
  SELECT stock_code, COUNT(DISTINCT d) AS n_descriptions,
         SUM(CASE WHEN prev_d IS NOT NULL AND d <> prev_d THEN 1 ELSE 0 END) AS changes
  FROM o GROUP BY stock_code
)
SELECT SUM(CASE WHEN changes > 0 THEN 1 ELSE 0 END)                  AS codes_that_change,
       SUM(changes)                                                  AS total_changes,
       SUM(n_descriptions - 1)                                       AS changes_if_no_flips,
       SUM(CASE WHEN changes > n_descriptions - 1 THEN 1 ELSE 0 END) AS codes_that_flip
FROM per_code;
