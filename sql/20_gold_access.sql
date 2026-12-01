-- 20_gold_access.sql
-- Analysts read Gold through named tables only (least privilege), not through a schema-level SELECT.
-- Why: a schema-level SELECT reaches every table the Gold pipeline creates in retail.gold, including its
-- __materialization_mat_* backing tables, which carry no row filter (G8). The test in sql/19 could not settle
-- this live, because the tester is also the pipeline owner and the owner can read its own tables (F032).
-- Supersedes the analyst grant on retail.gold in sql/09 (line 12). Owners and stewards keep schema-level
-- SELECT for now: they are accountable roles and may need the internals when investigating a run.
-- Run as yourself, in the role groups. Run each step with Run selected.

-- Step 1. Before: what analysts can read in gold, and where it comes from
SELECT table_name, privilege_type, inherited_from
FROM retail.information_schema.table_privileges
WHERE table_schema = 'gold' AND grantee = 'retail_data_analysts'
ORDER BY table_name, privilege_type;

SHOW GRANTS ON CATALOG retail;          -- check analysts hold no SELECT at catalog level, which would also reach gold

-- Step 2. Replace the schema-level SELECT with named grants. USE SCHEMA stays: analysts still need to reach the schema.
REVOKE SELECT ON SCHEMA retail.gold FROM `retail_data_analysts`;

GRANT SELECT ON TABLE retail.gold.daily_sales       TO `retail_data_analysts`;   -- row filter by country
GRANT SELECT ON TABLE retail.gold.fact_sales        TO `retail_data_analysts`;   -- row filter by country
GRANT SELECT ON TABLE retail.gold.daily_other_lines TO `retail_data_analysts`;   -- row filter by country
GRANT SELECT ON TABLE retail.gold.dim_date          TO `retail_data_analysts`;   -- reference data, no filter needed
GRANT SELECT ON TABLE retail.gold.dim_country       TO `retail_data_analysts`;   -- reference data, no filter needed

-- Step 3. After (targets)
-- 3a. Analysts: USE SCHEMA only on the schema. Expect 1 analyst row.
SHOW GRANTS ON SCHEMA retail.gold;

-- 3b. Analysts: SELECT on exactly the five named tables, none inherited, no internals. Expect 5 rows.
SELECT table_name, privilege_type, inherited_from
FROM retail.information_schema.table_privileges
WHERE table_schema = 'gold' AND grantee = 'retail_data_analysts'
ORDER BY table_name;

-- 3c. Control: any analyst privilege on a pipeline internal in gold. Target: 0 rows.
SELECT table_name, privilege_type, inherited_from
FROM retail.information_schema.table_privileges
WHERE table_schema = 'gold' AND grantee = 'retail_data_analysts'
  AND (startswith(table_name, '__materialization_mat_') OR startswith(table_name, 'event_log_'));

-- Step 4. After the next gold_sales run, rerun 3b: the five grants must survive a full recompute.
