-- 23_audit_lineage.sql
-- Who read or changed what: the audit log and lineage system tables, used as evidence for the controls register.
-- Run as yourself. Read only: every statement is a SELECT. Run each with Run selected.
-- Times in the system tables are UTC; add 5:30 for IST.

-- A0. Are the system tables available on this workspace? Expect rows from both.
SELECT 'audit' AS source, COUNT(*) AS events, MAX(event_time) AS latest FROM system.access.audit
UNION ALL
SELECT 'table_lineage', COUNT(*), MAX(event_time) FROM system.access.table_lineage;

-- A1. Who reads the certified-candidate product, and through what. A read has no target table.
SELECT created_by, entity_type, source_table_full_name,
       COUNT(*) AS reads, MIN(event_time) AS first_read, MAX(event_time) AS last_read
FROM system.access.table_lineage
WHERE source_table_full_name = 'retail.gold.daily_sales'
  AND target_table_full_name IS NULL
GROUP BY ALL
ORDER BY last_read DESC;

-- A2. Who writes to Gold, and through what (a pipeline, a notebook, the SQL editor).
-- Expect only the gold_sales pipeline in the last few days; anything else is a finding.
SELECT target_table_full_name, created_by, entity_type, entity_id,
       COUNT(*) AS writes, MAX(event_time) AS last_write
FROM system.access.table_lineage
WHERE target_table_full_name LIKE 'retail.gold.%'
GROUP BY ALL
ORDER BY last_write DESC;

--A2 Follow up;
SELECT target_table_full_name, created_by, entity_type, entity_id, MAX(event_time) AS last_write
FROM system.access.table_lineage
WHERE target_table_full_name LIKE 'retail.gold.%'
  AND entity_id <> 'cf9456d2-0570-4f9f-8a97-d373ccc05f33'
GROUP BY ALL
ORDER BY last_write DESC;

-- A3. Permission changes on retail objects: who granted or revoked what, and when.
-- 1 Dec should show the named grants on Gold (sql/20) and the schema-level REVOKE.
SELECT event_time, user_identity.email AS changed_by, action_name,
       request_params.securable_full_name AS object, request_params.changes AS changes
FROM system.access.audit
WHERE service_name = 'unityCatalog'
  AND action_name = 'updatePermissions'
  AND request_params.securable_full_name LIKE 'retail%'
ORDER BY event_time DESC
LIMIT 50;

-- A4. Tables dropped in retail: the 1 Dec incident (F033) should appear here as well as in Query History.
SELECT event_time, user_identity.email AS dropped_by, action_name,
       coalesce(request_params.full_name_arg, request_params.securable_full_name) AS object
FROM system.access.audit
WHERE service_name = 'unityCatalog'
  AND action_name ILIKE 'delete%'
  AND coalesce(request_params.full_name_arg, request_params.securable_full_name) LIKE 'retail.%'
ORDER BY event_time DESC
LIMIT 50;

-- D4. Control CTL_METADATA_NO_SENSITIVE (D025): analysts hold BROWSE on retail, so every name, comment and tag
-- value is visible to them. Flag comments or tag values that look like a customer ID (5 digits standing alone)
-- or an email address. Target: 0 rows, or only rows reviewed and recorded as exceptions.
WITH metadata AS (
  SELECT 'table comment' AS kind, table_schema || '.' || table_name AS object_name, comment AS text
  FROM retail.information_schema.tables WHERE comment IS NOT NULL
  UNION ALL
  SELECT 'column comment', table_schema || '.' || table_name || '.' || column_name, comment
  FROM retail.information_schema.columns WHERE comment IS NOT NULL
  UNION ALL
  SELECT 'table tag', schema_name || '.' || table_name, tag_value
  FROM retail.information_schema.table_tags
  UNION ALL
  SELECT 'column tag', schema_name || '.' || table_name || '.' || column_name, tag_value
  FROM retail.information_schema.column_tags
)
SELECT m.kind, m.object_name, m.text
FROM metadata m
LEFT ANTI JOIN retail.dq.control_exceptions e
  ON  e.control_id  = 'CTL_METADATA_NO_SENSITIVE'
  AND e.object_name = m.object_name
  AND e.review_by  >= current_date()
WHERE m.text RLIKE '(^|[^0-9])[0-9]{5}([^0-9]|$)'
   OR m.text RLIKE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}';

--D4 Control fail safe;
SELECT t, t RLIKE '(^|[^0-9])[0-9]{5}([^0-9]|$)' AS id_like,
          t RLIKE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}' AS email_like
FROM VALUES ('Customer 12345 complained'), ('contact jane.doe@example.com'), ('1,067,371 rows') AS v(t);