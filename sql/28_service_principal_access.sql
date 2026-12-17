-- sql/28_service_principal_access.sql  (run once, 17 Dec 2026; D037)
-- What the jobs' run-as identity, the service principal retail-deployer, needs to read, through its groups.
-- Members, set in the UI: retail_data_engineers, pii_readers, retail_all_regions.
--
-- Why this file exists: the first run as the service principal failed with
--   Principal 'retail-deployer' does not have SELECT on Table 'retail.silver.ref_stock_code'.
-- retail_data_engineers OWNS the catalog and the bronze, silver and gold schemas (sql/07), but owning a schema
-- lets you manage and grant on it, not read tables someone else owns. The reference tables are owned by
-- retail_data_stewards (D018). Until now every build ran as a person who could read everything (F052).
-- Grants go to groups, never to the service principal itself (D013): replace the member, keep the grants.

-- Step 1. Who owns what (evidence before the change)
SELECT table_schema, table_name, table_type, table_owner
FROM retail.information_schema.tables
WHERE table_schema IN ('bronze', 'silver', 'gold', 'dq', 'governance')
ORDER BY table_owner, table_schema, table_name;

-- Step 2. Read access where the pipelines and job notebooks read.
-- bronze: batch Bronze (Silver's source) and the streaming table (monitor).
-- silver: Silver, the reference tables (owned by stewards), product description events (Gold).
-- gold:   the Gold pipeline reads its own tables; the engineers build Gold, so they may read it.
-- Schema-level SELECT, so a new reference table needs no new grant. Masks and row filters still apply.
GRANT USE SCHEMA, SELECT ON SCHEMA retail.bronze TO `retail_data_engineers`;
GRANT USE SCHEMA, SELECT ON SCHEMA retail.silver TO `retail_data_engineers`;
GRANT USE SCHEMA, SELECT ON SCHEMA retail.gold   TO `retail_data_engineers`;

-- dq is owned by stewards. The engineers already have USE SCHEMA, SELECT and MODIFY (gate and monitor evidence);
-- the Silver pipeline also refreshes the quarantine view there.
GRANT CREATE MATERIALIZED VIEW ON SCHEMA retail.dq TO `retail_data_engineers`;

-- The key map is readable by pii_readers only (sql/16); the schema must be reachable too.
GRANT USE SCHEMA ON SCHEMA retail.governance TO `pii_readers`;

-- Step 3. Verify: what the two groups hold on the retail schemas
SELECT grantee, schema_name, privilege_type
FROM retail.information_schema.schema_privileges
WHERE grantee IN ('retail_data_engineers', 'pii_readers')
ORDER BY grantee, schema_name, privilege_type;
