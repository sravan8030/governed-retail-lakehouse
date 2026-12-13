-- 27_monitor_results.sql
-- Evidence table for the daily monitor (plan, 11 Dec): one row per check per business date checked.
-- Written by notebooks/32_daily_monitor.py. Run once, as yourself, with Run selected.

-- Step 1. The table
CREATE TABLE IF NOT EXISTS retail.dq.monitor_results (
  run_id        STRING        COMMENT 'Run ID of the job that ran the monitor; manual for a run outside a job',
  checked_at    TIMESTAMP     NOT NULL COMMENT 'When the check ran (UTC)',
  check_date    DATE          NOT NULL COMMENT 'Business date the check is about',
  check_name    STRING        NOT NULL COMMENT 'freshness, file_layout, rescued_rows, column_completeness, volume_rows, volume_sales, outlier_share or psi_<column>',
  metric_value  DECIMAL(22,4) COMMENT 'Observed value for the check date',
  baseline      DECIMAL(22,4) COMMENT 'Expected value: mean of the same weekday over the previous 8 trading weeks (volume), trailing average (outlier share)',
  lower_bound   DECIMAL(22,4) COMMENT 'Lowest value that passes',
  upper_bound   DECIMAL(22,4) COMMENT 'Highest value that passes',
  status        STRING        NOT NULL COMMENT 'pass, warn or alert',
  detail        STRING        COMMENT 'Plain-language reason for the status'
)
COMMENT 'Daily monitor evidence for the streaming Bronze feed: freshness against the trading calendar, file layout, rescued data, column completeness, volume and value against a same-weekday baseline, outlier share (D030, F043). Append only. Owner retail_data_owners; steward retail_data_stewards';

-- Step 2. Ownership and access, as for gate_results (D013, D029)
ALTER TABLE retail.dq.monitor_results OWNER TO `retail_data_owners`;
GRANT SELECT ON TABLE retail.dq.monitor_results TO `retail_data_stewards`;
ALTER TABLE retail.dq.monitor_results SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');

-- Step 2b. Append only: the evidence can't be edited after the fact
ALTER TABLE retail.dq.monitor_results SET TBLPROPERTIES ('delta.appendOnly' = 'true');

-- Step 2c. The daily numeric profile (stored for trends and the dashboard; not alerted on)
CREATE TABLE IF NOT EXISTS retail.dq.monitor_profile (
  run_id       STRING        COMMENT 'Run ID of the job that ran the monitor; manual for a run outside a job',
  checked_at   TIMESTAMP     NOT NULL COMMENT 'When the profile was taken (UTC)',
  check_date   DATE          NOT NULL COMMENT 'Business date profiled',
  column_name  STRING        NOT NULL COMMENT 'quantity, price or line_value',
  stat_name    STRING        NOT NULL COMMENT 'min, p05, median, mean, p95, max, empty_share or lines',
  stat_value   DECIMAL(22,4) COMMENT 'Value of the statistic for that date'
)
COMMENT 'Daily numeric profile of the streaming Bronze feed for trend analysis and the DQ dashboard. Not an alerting table: alerts are in monitor_results. Append only. Owner retail_data_owners; steward retail_data_stewards';
ALTER TABLE retail.dq.monitor_profile OWNER TO `retail_data_owners`;
GRANT SELECT ON TABLE retail.dq.monitor_profile TO `retail_data_stewards`;
ALTER TABLE retail.dq.monitor_profile SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');
ALTER TABLE retail.dq.monitor_profile SET TBLPROPERTIES ('delta.appendOnly' = 'true');

-- Step 3. Check
SHOW GRANTS ON TABLE retail.dq.monitor_results;
SHOW TBLPROPERTIES retail.dq.monitor_results ('delta.appendOnly');      -- expect true
SHOW TBLPROPERTIES retail.dq.monitor_profile ('delta.appendOnly');      -- expect true

-- Step 4. After a few days are checked: the monitor's view, newest first
-- SELECT check_date, check_name, metric_value, baseline, lower_bound, upper_bound, status, detail
-- FROM retail.dq.monitor_results ORDER BY check_date DESC, check_name;

-- Step 5 (13 Dec). Version the monitor: every row says which version of the checks produced it (D032).
-- Rows written before this are version 1 (monitor_version NULL). Adding a column is allowed on an append-only table.
ALTER TABLE retail.dq.monitor_results ADD COLUMN monitor_version STRING COMMENT 'Version of the monitor checks that wrote the row; NULL = v1 (before 13 Dec)';
ALTER TABLE retail.dq.monitor_profile ADD COLUMN monitor_version STRING COMMENT 'Version of the monitor that wrote the row; NULL = v1 (before 13 Dec)';

-- Step 6. Version 1 against version 2 for the replay, one row per date
-- SELECT check_date, coalesce(monitor_version, 'v1') AS version,
--        COUNT_IF(status = 'pass') AS pass, COUNT_IF(status = 'warn') AS warn, COUNT_IF(status = 'alert') AS alert
-- FROM retail.dq.monitor_results WHERE check_date BETWEEN '2011-12-01' AND '2011-12-09'
-- GROUP BY 1, 2 ORDER BY 1, 2;
