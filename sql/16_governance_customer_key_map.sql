-- 16_governance_customer_key_map.sql
-- Surrogate key for customers (D010, open item O3 in docs/data_protection.md).
-- Silver and the quarantine table carry customer_key, never customer_id. The link back to the real ID lives only here,
-- in a steward-owned table that only pii_readers can read. Minimise rather than mask: no raw ID leaves Bronze.
-- A hash of the ID was rejected (D010): with only 5 digits, every hash can be reversed by trying all 100,000 values.
-- Run as a member of pii_readers and retail_all_regions (customer_id is masked and rows are filtered otherwise).

--Step 1: the table
CREATE TABLE IF NOT EXISTS retail.governance.customer_key_map (
  customer_id  STRING    NOT NULL COMMENT 'Source customer ID (pii = pseudonymous_id). Readable by pii_readers only',
  customer_key BIGINT    NOT NULL COMMENT 'Surrogate key used in Silver and Gold. Random order, so it reveals nothing about the ID',
  first_seen   TIMESTAMP NOT NULL COMMENT 'When this ID was first given a key',
  CONSTRAINT pk_customer_key_map PRIMARY KEY (customer_id)
) COMMENT 'Customer ID to surrogate key (D010). Keys are assigned once and never change. Owned by retail_data_stewards; SELECT for pii_readers only';

-- Enforced. Comment out after the first run
ALTER TABLE retail.governance.customer_key_map ADD CONSTRAINT valid_customer_id CHECK (customer_id RLIKE '^[0-9]{5}$');
ALTER TABLE retail.governance.customer_key_map ADD CONSTRAINT positive_key CHECK (customer_key > 0);

--Step 2: classification, ownership and access
ALTER TABLE retail.governance.customer_key_map ALTER COLUMN customer_id SET TAGS ('pii' = 'pseudonymous_id');
ALTER TABLE retail.governance.customer_key_map OWNER TO `retail_data_stewards`;
ALTER TABLE retail.governance.customer_key_map
  SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');
GRANT SELECT ON TABLE retail.governance.customer_key_map TO `pii_readers`;

--Step 3: assign keys to new IDs only. Rerun before every Silver build; existing keys never change.
-- MERGE ... WHEN NOT MATCHED inserts only IDs not already in the map (like a SAS MERGE keeping if b and not a).
MERGE INTO retail.governance.customer_key_map m
USING (
  SELECT customer_id,
         (SELECT coalesce(MAX(customer_key), 0) FROM retail.governance.customer_key_map)
           + ROW_NUMBER() OVER (ORDER BY rand()) AS customer_key
  FROM (SELECT DISTINCT customer_id
        FROM retail.bronze.transactions b
        WHERE customer_id IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM retail.governance.customer_key_map k WHERE k.customer_id = b.customer_id))
) n
ON m.customer_id = n.customer_id
WHEN NOT MATCHED THEN INSERT (customer_id, customer_key, first_seen) VALUES (n.customer_id, n.customer_key, current_timestamp());

--Step 4: evidence
-- 4a. Every Bronze customer ID has exactly one key (target: 0 rows each)
SELECT DISTINCT b.customer_id
FROM retail.bronze.transactions b
LEFT ANTI JOIN retail.governance.customer_key_map k ON k.customer_id = b.customer_id
WHERE b.customer_id IS NOT NULL;

SELECT customer_id, COUNT(*) AS copies FROM retail.governance.customer_key_map GROUP BY customer_id HAVING COUNT(*) > 1;
SELECT customer_key, COUNT(*) AS copies FROM retail.governance.customer_key_map GROUP BY customer_key HAVING COUNT(*) > 1;

-- 4b. Size: one row per distinct customer. Compare with COUNT(DISTINCT customer_id) in Bronze
SELECT (SELECT COUNT(*) FROM retail.governance.customer_key_map)                                          AS keys,
       (SELECT COUNT(DISTINCT customer_id) FROM retail.bronze.transactions WHERE customer_id IS NOT NULL) AS bronze_customers;

-- 4c. Rerun step 3, then 4b again: the key count must not change (keys are stable)

-- 4d. Coverage-control exception. customer_id here is tagged pii but deliberately has no mask: protection is by access
-- (pii_readers only), and a mask would hide the only copy of the link. PII coverage control (CTL_PII_COVERAGE, sql/11)
-- would list it, so record an approved, time-limited exception, then rerun the control (target: 0 rows).
INSERT INTO retail.dq.control_exceptions VALUES
 ('CTL_PII_COVERAGE', 'governance.customer_key_map.customer_id',
  'Protected by table access (SELECT for pii_readers only); a mask would hide the only copy of the customer_id to customer_key link (D010)',
  'retail_data_stewards', current_date(), date_add(current_date(), 90));
