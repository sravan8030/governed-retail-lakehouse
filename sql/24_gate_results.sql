-- 24_gate_results.sql
-- Evidence table for the promotion gate (plan, 8 Dec): one row per gate check, pass or fail.
-- Written by notebooks/26_gate_checks.py, task 2 of the job silver_gold_gate. Run once, as yourself, with Run selected.

-- Step 1. The table
CREATE TABLE IF NOT EXISTS retail.dq.gate_results (
  job_run_id         STRING        COMMENT 'Run ID of the job that ran the gate; manual for a run outside a job',
  checked_at         TIMESTAMP     NOT NULL COMMENT 'When the checks ran (UTC)',
  bronze_rows        BIGINT        NOT NULL,
  silver_rows        BIGINT        NOT NULL,
  quarantine_rows    BIGINT        NOT NULL,
  unaccounted_rows   BIGINT        NOT NULL COMMENT 'T01: bronze - silver - quarantine; must be 0',
  value_difference   DECIMAL(22,4) NOT NULL COMMENT 'T02: bronze value - silver value - quarantine value; must be 0',
  quarantine_rate    DECIMAL(9,6)  NOT NULL COMMENT 'T03: quarantine_rows / bronze_rows',
  threshold          DECIMAL(9,6)  NOT NULL COMMENT 'T03 limit used for this run (D022: 0.05)',
  t01_pass           BOOLEAN       NOT NULL,
  t02_pass           BOOLEAN       NOT NULL,
  t03_pass           BOOLEAN       NOT NULL,
  gate_pass          BOOLEAN       NOT NULL COMMENT 'All three passed: Gold may be refreshed'
)
COMMENT 'Promotion gate evidence: every decision to refresh Gold or stop, with the numbers it was based on (D029). Append only. Owner retail_data_owners; steward retail_data_stewards';

-- Step 2. Ownership and access: a group owns it (D013); stewards and owners read it
ALTER TABLE retail.dq.gate_results OWNER TO `retail_data_owners`;
GRANT SELECT ON TABLE retail.dq.gate_results TO `retail_data_stewards`;
ALTER TABLE retail.dq.gate_results SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');

-- Step 2b. Append only: Delta refuses UPDATE and DELETE on this table, whoever runs them. Engineers inherit MODIFY
-- on schema dq (needed for the job to append), so without this the evidence could be edited after the fact.
ALTER TABLE retail.dq.gate_results SET TBLPROPERTIES ('delta.appendOnly' = 'true');

-- Step 3. Check
DESCRIBE TABLE EXTENDED retail.dq.gate_results;
SHOW GRANTS ON TABLE retail.dq.gate_results;
SHOW TBLPROPERTIES retail.dq.gate_results ('delta.appendOnly');      -- expect true

-- Step 4. After the first row is written (notebook 26), prove an edit is refused. Expect an error, nothing deleted.
-- DELETE FROM retail.dq.gate_results WHERE job_run_id = 'manual';

-- Step 5 (13 Dec, after INC-002). T04: quarantine rate per business date. Rows written before this have NULL in
-- the new columns (T04 did not exist). Adding columns is allowed on an append-only table.
ALTER TABLE retail.dq.gate_results ADD COLUMNS (
  worst_day      DATE         COMMENT 'T04: business date with the highest quarantined share (source_overlap excluded)',
  worst_day_rate DECIMAL(9,6) COMMENT 'T04: that date''s quarantined lines / Bronze lines',
  day_threshold  DECIMAL(9,6) COMMENT 'T04 limit used for this run (0.15)',
  t04_pass       BOOLEAN      COMMENT 'T04 passed: no business date above day_threshold'
);
