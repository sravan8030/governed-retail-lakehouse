# Build journal

## 2026-10-30

**Done**
- Set up Databricks Free Edition and explored the interface.
- Created the `retail` catalog and schemas `bronze`, `silver`, `gold` and `dq`, each with a description stating its purpose.
- Removed the auto-created `default` schema (see D001 in `docs/decisions.md`).
- Confirmed 100% description coverage on schemas with a query on `retail.information_schema.schemata`.

**Learned**
- Unity Catalog metadata can be queried, so completeness checks on metadata can be automated.
- The SQL editor's comment panel is for discussing a query; object descriptions live on the object itself.

**Next**
- Convert *Online Retail II* sheets to CSV, create the landing volume and upload the files.

## 2026-11-01

**Done**
- Explored `information_schema` (29 views): inventory, privileges, tags, masks and filters, constraints, routines.
- Confirmed `system.access.audit` is available in Free Edition.
- Profiled audit activity by identity: 1 human identity, 10 service identities, plus `System-User`. Machine identities generate most Unity Catalog events (one service identity alone: 10,419 events vs 2,466 human).
- Ran a privileged machine-activity review: 180 create/update/delete/permission events by 3 service identities. All traced to Databricks maintaining platform-owned objects (`system`, `samples`, `system.ai`); none changed project data or permissions. Schema updates on `retail.*` matched the times the catalog and schemas were created (background registration, no content change).
- Created three scoped audit views in `retail.dq` (`audit_users`, `audit_retail`, `audit_privileged_changes`), each with a description. See `sql/03_setup_audit_views.sql`.
- Wrote `docs/concept_map.md`: SAS/UNIX and Teradata mapped to Unity Catalog.

**Findings**
- F001: UCI's dataset listing for Online Retail II shows "541.91K Features"; the dataset has 8 columns, and 541,910 is the row count of the 2010–2011 sheet. Metadata error in a public catalogue.
- F002: Audit records human and service identities separately; `run_by` and `run_as` show delegation. Machine identities appear as IDs and need mapping to be meaningful.
- F003: The platform masks columns in its own audit data (`system.access.audit`, `system.query.history`).
- F004: Seven external HTTP connectors (Gmail, Slack, GitHub and others) exist in `system.ai`, created by the platform, not listable. In production these would need an approval record.
- F005: Reserved admin groups receive access to the `system` catalog automatically. Built-in privileged access should be documented, not discovered.

**Learned**
- `information_schema` ≈ SAS `DICTIONARY` tables / Teradata DBC views, plus owners, tags and privileges; it is permission-aware.
- Raw audit is account-wide and noisy; governance value comes from scoped views (human, project, privileged).
- Views store the query, not the data, so they are always current with the source.
- `BROWSE` separates discovering data from accessing it; ABAC turns classification (tags) into enforcement, so tag quality becomes a control.

## 2026-11-02

**Done**
- Created the landing volume `retail.bronze.landing` with a description.
- Uploaded the original `online_retail_II.xlsx` and converted both sheets to CSV in a Databricks notebook (pandas, `dtype=str`) rather than Excel "Save As", so dates and IDs are not reformatted and the step is repeatable. See `pgms/Excel_to_CSV.py`.
  - Year 2009-2010: 525,461 rows
  - Year 2010-2011: 541,910 rows
- Created `retail.bronze.transactions`: all columns `STRING`, every column described, plus load metadata (`_source_file`, `_loaded_at`) and `_rescued_data`. See `sql/02_bronze_load.sql`.
- Loaded Bronze and reconciled to source:

| Check | Expected | Actual | Result |
| --- | --- | --- | --- |
| 2009–2010 file | 525,461 | 525,461 | Pass |
| 2010–2011 file | 541,910 | 541,910 | Pass |
| Total | 1,067,371 | 1,067,371 | Pass |
| Rows with `_rescued_data` | 0 | 0 | Pass |

**Issue found and closed (same day)**
- The first Bronze `INSERT` read the CSVs without `inferColumnTypes => false`, so values were type-inferred (dates as timestamps, prices as numbers) and then cast back to text. Row counts were correct, but values were not guaranteed to be byte-for-byte as received.
- Fix: dropped, recreated and reloaded `retail.bronze.transactions` with `inferColumnTypes => false`.
- Evidence: reconciliation re-run and passed (525,461 + 541,910 = 1,067,371 rows; 0 rescued). Spot-check shows source text unchanged: `invoice_date` = `2010-12-01 08:26:00`, `price` = `2.55`, `customer_id` = `17850` (no `.0` added by the Excel conversion). All columns typed `STRING`.
- Lesson: the drop-and-recreate reset the table's Delta history, so the first (inferred) load is no longer visible in `DESCRIBE HISTORY`.
- Bronze load changed in Databricks to a rerunnable pattern: `CREATE TABLE IF NOT EXISTS` then `INSERT OVERWRITE` (no `DROP`), which keeps the table's history, comments, owner, grants and tags on every rerun.

**Learned**
- `_rescued_data` ≈ SAS "invalid data" notes, except the original value is kept rather than set to missing.
- `read_files` is a built-in table-valued function (≈ `INFILE` + `PROC IMPORT`); it respects volume permissions.
- Databricks SQL: keywords and object names are case-insensitive; text values, `LIKE` and file names are case-sensitive (same as SAS on UNIX).
- Lengths: `STRING` has no declared length; `VARCHAR(n)` is a constraint, so lengths and types belong in Silver, set from profiling.
- Python basics: aliases (`pd`), library functions vs object methods, f-strings, `index=False`, indentation as `DO … END`, filtering returns a new table unless assigned.
- `TRUNCATE TABLE` has no `IF EXISTS`; `INSERT OVERWRITE` replaces contents in one atomic step and keeps the table's definition, controls and history.
- `.ipynb` (Jupyter notebook format) stores outputs as well as code, so it can carry data rows into Git. The repo holds plain source files only.

**Next**
- Copy the updated Bronze load from Databricks into `sql/02_bronze_load.sql` in the repo (the repo copy still has `DROP TABLE` and `INSERT INTO`).
- Profile Bronze (nulls, duplicates, negatives, zero prices, cancellations, non-product codes, length distributions) into `findings.md`. Planned for Wednesday 4 Nov; Bronze is ready, so it can start earlier.

## 2026-11-03 to 2026-11-04

**Done**
- Wrote `sql/04_profile_bronze.sql` (P0–P12) and profiled `retail.bronze.transactions`, then ran follow-up queries where a result raised a question (P9b–c, P10b–c, P12b).
- Logged 19 profiling findings (F006–F024) in `docs/findings.md`, each with its DQ dimension, size, open question and proposed treatment, plus a checks-run table recording when each check ran and what it returned.
- Every count reconciles back to the Bronze total of 1,067,371 rows.

**Main findings**
- Customer ID missing on 22.77% of rows (F006). Kept, flagged `has_customer`.
- 34,335 extra duplicate copies (3.22%), two-thirds from the two source files overlapping on 1–9 Dec 2010 (F008).
- Non-product lines mixed into sales: postage, fees, discounts, manual adjustments, bad debt, vouchers, test records (F012, F016, F019). Needs a `line_type` classification driven by a reference list, not a code pattern.
- No product master: one stock code carries several descriptions (F014). Whitespace explains only 78 of 5,698 distinct descriptions (F024), so a frequency rule is still needed.
- All 135 days with no data are explained: 104 Saturdays (no Saturday trading), 17 UK bank holidays including the one-off Royal Wedding holiday, holiday Sundays and the Christmas shutdown (F015). The one Saturday with data (5 Dec 2009) is genuine trading.
- Country is free text: placeholder "Unspecified", regions that aren't countries, mixed naming (EIRE, USA, RSA) (F022). 13 customers have two countries; 5 use both at the same time, so country can't be a pure customer attribute (F023).
- Free-text fields carry staff names and write-off reasons (F017, F021).

**Silver design taken from profiling**
- Derived columns: `line_type`, `invoice_type`; flags `has_customer`, `is_free_item`, `is_return`, `country_conflict`.
- Quarantine reasons: `source_overlap`, `duplicate_in_file`, `test_record`, `unknown_invoice_type`, `unknown_country`.
- Reference tables, each needing an owner: stock-code classification, country to ISO 3166 code, trading calendar, write-off reason codes.
- Geographic reporting uses the country on the transaction, never the customer's country.

**Learned**
- Profile, don't fix: Bronze stays as received; every anomaly becomes a finding with a treatment, applied in Silver.
- Count a problem at both levels. Whitespace affects 19.9% of rows but only 1.4% of distinct values; reporting only the first overstates it.
- Placeholders such as "Unspecified" are missing values a NULL/blank check can't see.
- Reference data that can't be derived by rule (one-off holidays, substitute days, non-product codes) has to be loaded from a maintained list.
- Code length and pattern can't classify stock codes: products and non-products overlap at lengths 4 to 8.
- SQL: `UNPIVOT` (≈ `PROC TRANSPOSE`); `COUNT(DISTINCT struct(...))` so NULLs count; `sequence()` + `explode` to build a calendar; `LEFT ANTI JOIN` to find what's missing; `try_cast` to test types on `STRING` columns.

**Next**
- Save the follow-up queries (P9b–c, P10b–c, P12b) into `sql/04_profile_bronze.sql`.
- Copy the `INSERT OVERWRITE` Bronze load into `sql/02_bronze_load.sql`; remove the stray "k" at the end of `sql/03_setup_audit_views.sql`; commit and push.
- Record decisions D003–D005 in `docs/decisions.md`.
- CDMP Fundamentals exam on Saturday 7 Nov takes priority.
- After the exam: definitions, critical data elements and `rules/silver_transactions.yaml`, then the Silver build.

## 2026-11-11 to 2026-11-15

**Done**
- Passed CDMP Data Management Fundamentals (7 Nov).
- Wrote `docs/definitions.md`: 15 business terms, 9 critical data elements, 4 reference tables and 5 open questions for the business owner, each tied to profiling findings.
- Recorded decisions D003–D011 in `docs/decisions.md`.
- Tagged the 7 source CDE columns `cde = true` and `customer_id` `pii = pseudonymous_id` (`sql/05_governance_tags.sql`). Verified with `information_schema.column_tags`.
- Created `retail.governance` for policy functions, wrote the mask `mask_pseudonymous_id` and attached it to `customer_id` (`sql/06_governance_masking.sql`).
- Created the account group `pii_readers`.

**Evidence**

| Test | Expected | Result |
| --- | --- | --- |
| Mask, not in `pii_readers` (as table owner) | IDs shown as `*****`; nulls unchanged | 824,364 `*****`, 243,007 null: Pass |
| Mask, after joining `pii_readers` | Real IDs | 17841, 14911, 12748 … ; null still 243,007: Pass |
| Control: every `pii` column has a mask | 0 rows | 0 rows: Pass |
| Negative test: tag `country` as `pii` without a mask | 1 row (country) | 1 row: Pass (control caught it) |
| After removing the test tag | 0 rows | 0 rows: Pass |

**Learned**
- `is_account_group_member()` checks the person running the query, on every query. Access isn't stored in the data, so removing someone from the group takes effect on their next query. One mask replaces the Teradata pattern of a view per role.
- A mask is fine-grained RBAC: role-based, applied inside the data. ABAC goes further: one policy on a tag masks every tagged column, so a tagged-but-unmasked gap can't happen. Without ABAC, the control query covers that gap.
- An unsalted hash of a short ID is reversible by brute force (5 digits = 100,000 values), so it isn't pseudonymisation. Redact in Bronze; use a surrogate key with a restricted mapping in Silver.
- Masks affect jobs as well as people: any check or build that reads `customer_id` must run as a `pii_readers` member, or it sees `*****`.
- `information_schema` views name the same things differently (`catalog_name` vs `table_catalog`). A control joined on the wrong names matches nothing and passes silently.
- Test that a control fails when it should, not only that it passes.

**Next**
- Commit `docs/definitions.md`, `docs/decisions.md`, `sql/05_governance_tags.sql`, `sql/06_governance_masking.sql` and this journal.
- Week 2 continues: ownership and grants (who owns each schema; groups for engineers and analysts), then lineage.
- Try ABAC (a tag-driven policy) if Free Edition supports it.

## 2026-11-16 to 2026-11-24

**Done**
- Created four account groups: `retail_data_owners`, `retail_data_stewards`, `retail_data_engineers`, `retail_analysts`.
- Moved technical ownership of the catalog, all five schemas and their objects from my user to groups (`sql/07_governance_ownership.sql`): engineers own the catalog, `bronze`, `silver` and `gold`; stewards own `dq` and `governance`.
- Recorded business ownership as `data_owner` and `data_steward` tags on the catalog, and added both keys to the tag vocabulary in `docs/definitions.md`.
- Granted least-privilege access to groups: discovery for all; analysts read Gold only; owners read Silver, Gold and DQ results; stewards read every data layer; engineers write rows into `dq`.
- Dropped `bronze.test`, an unexplained leftover table.
- Created `retail.dq.control_exceptions` for documented exceptions to controls.
- Recorded F025, D013 and D014.

**Evidence**

| Test | Expected | Result |
| --- | --- | --- |
| Group membership check before transfer | All four true | All true: Pass |
| Control `CTL_OWNERSHIP_NO_PERSON` before transfer (negative test) | Person-owned objects listed | 9 rows (5 schemas, 4 tables/views): Pass |
| Audit view after transfer to stewards | Works | `INSUFFICIENT_PERMISSIONS`: the view's owner lacks access to `system.access` |
| Grant stewards access to `system.access.audit` | Granted | `PERMISSION_DENIED`: no `MANAGE` on catalog `system` in Free Edition (F025) |
| Audit views returned to my user as exceptions | View works | 21,668 rows: Pass |
| Control after transfer, excluding recorded exceptions | 0 rows | 0 rows: Pass |
| Schema grants | Match the access matrix | 18 rows, all match: Pass |
| Catalog grants | `BROWSE`, `USE_CATALOG` for owners, stewards, analysts | 6 rows: Pass |
| Business-ownership tags | 2 tags on `retail` | 2 rows: Pass |

**Learned**
- A Unity Catalog owner is not a DAMA data owner. `OWNER` is a technical right (it can grant access), like `chown`; business accountability is recorded separately, as tags.
- Objects should be owned by groups, never people: a person-owned object is orphaned when they leave.
- Changing a schema's owner does not change the owners of objects inside it, like `chown` without `-R`.
- Schema grants also cover tables created later, unlike `chmod` on a directory.
- A view runs with its owner's rights, as in Teradata. Moving a view's ownership can break it if the new owner can't read the source tables.
- `GRANT` takes one principal per statement. For the same access across several groups, grant to an access group and make the role groups members.
- A control should be seen to fail before it passes. A control written for one person (`'sravan%@%'`) would miss everyone else; the general pattern (`'%@%'`) catches any person.
- An exception is acceptable when it is recorded with a reason, an accountable group and a review date. Keeping exceptions in a table lets the control pass without hiding anything.
- Owners do not appear in `schema_privileges`; ownership and grants need separate evidence.

**Next**
- Tag-vocabulary control (rule 3 in `definitions.md` section 5).
- Row filter by country; ABAC trial on the `pii` tag; data protection note.
- Reference tables in Silver, then the rules file and the Silver build as a declarative pipeline.

## 2026-11-24 (continued): tag vocabulary, group rename, row filter

**Done**
- `sql/08_governance_tag_controls.sql`: approved tag vocabulary as reference data (`retail.governance.tag_vocabulary`, owned by stewards) and control `CTL_TAG_VOCABULARY`.
- Found and fixed a leftover test tag (`pii = test` on `country`) that had silently broken the PII mask control (F026). Negative-test lines in `06` commented out in both the notebook and the repo.
- The ownership control caught `tag_vocabulary` owned by me; ownership moved to stewards. Standing rule from now on: assign the owning group on the line after every `CREATE`.
- Renamed `retail_analysts` to `retail_data_analysts` without a rename feature: created the new group, moved the grants, revoked from the old one, ran a four-part retirement checklist, then deleted it (F027, D015).
- `sql/09_governance_row_filter.sql`: country mapping table, row filter `filter_country` on `bronze.transactions`, and `retail_all_regions` with the three role groups nested in it (D016).

**Evidence**

| Test | Expected | Result |
| --- | --- | --- |
| `CTL_TAG_VOCABULARY`, first run | 0 rows | 1 row: `country`, `pii = test` (real leftover): Fail, correctly |
| PII mask control, rerun | 0 rows | 1 row: `country`, with no mask: confirms the silent break |
| Both controls after removing the tag | 0 rows | 0 rows each: Pass |
| Ownership control after creating `tag_vocabulary` | 0 rows | 1 row: `governance.tag_vocabulary`; 0 after fix |
| Retirement checklist for `retail_analysts` | 0 everywhere | 0 grants, 0 owned objects, 0 references; UI tabs clear: Pass |
| `retail_data_analysts` grants | 4 | `BROWSE`, `USE_CATALOG`, Gold `SELECT`, `USE_SCHEMA`: Pass |
| Row filter, analyst only | United Kingdom only | 1 country, 981,330 rows: Pass |
| Row filter, all-regions directly | All rows | 43 countries, 1,067,371 rows: Pass |
| Row filter, all-regions through nested role groups | All rows | 43 countries, 1,067,371 rows: Pass |

**Learned**
- A vocabulary control catches what a dependent control misses: the mask control only looks for `pii`, so a misspelled or test tag goes unseen.
- Controls protect only when they run regularly. Two real breaks were found today simply by rerunning controls.
- Backticks for names, single quotes for values.
- `USE CATALOG` and `USE SCHEMA` are gates, like UNIX `x` on a directory; `SELECT` is the read, like `r` on a file.
- `GRANT` takes one principal per statement.
- Account groups can't be renamed in Free Edition, and `DROP GROUP` only handles legacy local groups. Grants are held against the group's ID, so revoke before deleting.
- A mapping table that stores group names as text has no referential integrity: a typo gives access to nobody, silently.
- One row filter per table, but the function can take several columns and combine rules; the mapping table can be generalised to (group, attribute, value).
- `is_account_group_member` follows nested groups, so access can be granted to role groups through an access group.
- `ALTER TABLE ... DROP ROW FILTER` and `ALTER COLUMN ... DROP MASK` remove protections; keep such lines out of build scripts.

**Next**
- ABAC trial on the `pii` tag; data protection note.
- Reference tables in Silver.

## 2026-11-24 (afternoon): ABAC policy on the governed `pii` tag

**Done**
- `sql/11_governed_value_tags_ABAC.sql`: `pii` made a governed tag with three allowed values; per-column mask on `customer_id` replaced by one ABAC column-mask policy, `mask_pii_pseudonymous`, on schema `retail.bronze` (D017).
- PII coverage control v2: counts a column as covered by a per-column mask or by a matching mask policy that exempts `pii_readers` (F028). v1 in `06` commented out as superseded.

**Evidence**

| Test | Expected | Result |
| --- | --- | --- |
| Governed tag, value `test` | Refused | `UC_TAG_POLICY_VALUE_NOT_ALLOWED`: Pass |
| Policy only, inside `pii_readers` | Real IDs | 17841, 14911, ...: Pass |
| Policy only, outside `pii_readers` | `*****` | `*****`: Pass |
| Coverage v2, `country` tagged `quasi_id` | 1 row | 1 row; 0 after `UNSET`: Pass |

**Learned**
- ABAC policies are visible in `information_schema.abac_policy_definitions`, so coverage can be checked in SQL.
- `DROP POLICY` has no `IF EXISTS`.
- When protection changes, detection must change with it: v1 of the coverage control reported a false gap the moment the mask moved to a policy.

## 2026-11-27: interview, data protection note, re-plan

**Done**
- 7-Eleven GSC first-round interview.
- `docs/data_protection.md`: what is protected and why, seven controls (preventive, guard, detective), before-and-after evidence, what a pipeline must run as, platform limits, open items.
- Plan re-dated: three unstarted days moved onto 28-29 Nov; the 17 Dec buffer is used up.

## 2026-11-28: trading calendar reference table

**Done**
- `sql/12_silver_ref_trading_calendar.sql`: `retail.silver.ref_trading_calendar`, built from the published bank holiday list and business rules, not from the data (D018). Owned by stewards, tagged with business owner and steward, two enforced `CHECK` constraints.

**Evidence**

| Test | Expected | Result |
| --- | --- | --- |
| Days by reason, 1 Dec 2009 to 9 Dec 2011 | 604 trading; 104 Saturday, 17 bank holiday, 8 shutdown, 6 holiday Sunday; 739 total | As expected, running total 739: Pass |
| Unparsed invoice dates in Bronze | 0 | 0: Pass |
| Calendar reconciled to Bronze | 0 rows | 0 rows: Pass (confirms the six holiday Sundays) |
| Owner and tags | Stewards; `data_owner`, `data_steward` | As expected: Pass |
| Insert a closed day with no reason | Refused | `DELTA_VIOLATE_CONSTRAINT_WITH_VALUES` on `reason_matches_flag`: Pass |

**Learned**
- `CHECK` constraints on Delta tables are enforced (preventive); `PRIMARY KEY` is informational only.
- A window's order goes inside `OVER`. A final `ORDER BY` only sorts the output, and an `ORDER BY` in a CTE is not guaranteed: a running total without one ran without error and came out wrong in the middle rows.
- `SUM(COUNT(*)) OVER` needs a `GROUP BY` because of the inner aggregate; `SUM(col) OVER` works on detail rows without one.

- `sql/13_silver_ref_country.sql`: `retail.silver.ref_country`, 43 source values mapped to a standard code (D019).

| Test | Expected | Result |
| --- | --- | --- |
| Shape | 39 ISO, 2 user-assigned, 1 unknown, 1 reserved; 1 domestic | As expected: Pass |
| Every Bronze value mapped | 0 rows | 0 rows: Pass |
| Row conservation through the join | 1,067,371 both sides | 1,067,371 = 1,067,371: Pass |
| Rows by code type | 1,064,836 / 1,718 / 756 / 61 | As expected (99.76% ISO): Pass |
| Tags on both Silver tables | `data_owner`, `data_steward` each | 4 rows: Pass |
| Insert code `gbr` | Refused | `DELTA_VIOLATE_CONSTRAINT_WITH_VALUES` on `valid_code`: Pass |

- Learned: an anti join catches missing mappings, but only a row-count comparison catches duplicate ones, because the primary key isn't enforced.

- `sql/14_silver_ref_stock_code.sql`: `retail.silver.ref_stock_code`, 61 codes outside the standard product scheme, with line type (D020). Standard-scheme codes are products by rule; anything else is quarantined.

| Test | Expected | Result |
| --- | --- | --- |
| Shape | 61 codes, 20 needing review | As expected: Pass |
| Every line classified by table or rule | 0 rows | 0 rows: Pass |
| Table and rule never overlap | 0 rows | 0 rows: Pass |
| Rows by line type | product 1,061,458 ... bad_debt 6; 1,067,371 total; no unknown | All counts match: Pass |
| Insert `'post '`; insert line type `commission` | Refused | Refused by `normalised_code`; by `valid_line_type`: Pass |

- `sql/15_silver_ref_writeoff_reason.sql`: `retail.silver.ref_writeoff_reason`, 207 free-text reasons on stock adjustment lines mapped to nine reason codes (D021).
- F029: `''` in a Databricks SQL string is two adjacent strings joined, not an escaped quote. Five reason texts lost their apostrophes and stopped matching; one became a duplicate key. Fixed with `\'` in all four scripts and reloaded.

| Test | Expected | Result |
| --- | --- | --- |
| Shape | 207 texts, 51 tentative | As expected: Pass |
| Every described line maps (first run) | 0 rows | 5 rows, all with apostrophes: Fail, correctly (F029) |
| Rows by reason code (first run) | 3,457 | 3,458: the duplicate `cant find` doubled a line: Fail, correctly |
| Duplicate keys after the fix | 0 rows | 0 rows: Pass |
| Every described line maps, after the fix | 0 rows | 0 rows: Pass |
| Rows by reason code, after the fix | not_given 2,689; damage 312 ... donation 11; 3,457 total | All counts match, no unmapped: Pass |
| Insert `Damaged`; insert code `theft` | Refused | Refused by `normalised_text`; by `valid_reason_code`: Pass |
| Four Silver tables owned by stewards, eight tag rows | As stated | As stated: Pass |

- Headline for the business owner: 2,788 of 3,457 write-offs (81%) have no usable reason (2,689 with no description, 99 unknown). Recommend a reason-code field at source.

**Learned**
- Primary keys are informational in Databricks. The conservation check (rows in = rows out) found a duplicate the completeness check could not see; every reference table needs a duplicate-key check.
- A constraint can compare a value with a cleaned copy of itself (`x = upper(trim(x))`) to guarantee keys are stored in the form the lookup uses.
- `MIN` and `MAX` on string columns compare text, so `99` sorts above `988`; cast before comparing.
- `COALESCE(table, rule, 'unknown')` sets a priority order: the reference table first, then the rule, then the fallback.

**Next**
- Rules YAML and the CLI smoke test (Sun 29 Nov); Silver pipeline (Mon 30 Nov).

## 2026-11-29: rules file

**Done**
- `rules/silver_transactions.yaml`: 19 row rules (15 error, 4 warn) and 3 table checks, one or more per CDE, each with dimension, criticality, quarantine reason or flag, and source finding (D022).
- R18 (source overlap) uses an exact file-name match; `_source_file` values confirmed from Bronze. Rewritten as a pass condition without `NOT`, naming only the file that loses the overlap.

**Evidence**

| Test | Expected | Result |
| --- | --- | --- |
| Rows R18 will quarantine | Old file, 1 to 9 Dec 2010 | 22,523 rows, 1 Dec 08:26 to 9 Dec 20:01 |
| Old-file overlap rows missing from the new file (null-safe join on all columns) | 0 | 0: Pass. R18 drops copies only |
| Rules file parses | 19 rules, 3 checks | Parses (after fixing an unquoted colon that broke it) |

**Learned**
- In YAML, a colon followed by a space inside unquoted text starts a new key. A rules file needs a parse check on every change, before any pipeline loads it: the first CI test.
- In `LIKE`, `_` matches any one character; use exact matches for file names.
- `try_` functions (`try_cast`, `try_to_timestamp`) return NULL instead of failing the query; compare with the raw value to tell a bad value from a missing one.
- A precedence rule that drops one source's rows must be tested first: prove every dropped row exists in the source that wins.

## 2026-11-29 (afternoon): CLI and bundle smoke test

**Done**
- Databricks CLI v1.28.0 installed with winget; `uv` 0.13.10 installed for the bundle build.
- Scoped personal access token, 7-day life, auto-scope off. First token had `workspace:read` and was refused; replaced with write on `workspace`, `files`, `jobs`, `pipelines` and read on `unity-catalog` (F030).
- Sample bundle (`default-python`, serverless, catalog `workspace`) in a scratch folder outside the repo: validated, deployed, inspected, destroyed.

**Evidence**

| Step | Expected | Result |
| --- | --- | --- |
| `databricks -v` | Version | v1.28.0 (after a PATH refresh): Pass |
| `current-user me`, `catalogs list` | User; `retail` listed | Both: Pass. Scoped tokens work on Free Edition |
| `bundle validate` with `workspace:read` | Pass | 403 on `workspace/mkdirs`: Fail, correctly |
| `bundle validate` with write scopes | Validation OK | Validation OK: Pass |
| `bundle deploy` | Job and pipeline created | Failed until `uv` installed; then 20 files uploaded, 2 resources created: Pass |
| Resources in the UI | `[dev]` prefix, schedule paused | As expected: Pass |
| `bundle destroy` | Both removed, `.bundle` empty | As expected: Pass |

**Learned**
- Token scopes have read and write levels. Least privilege works: the read-only token was refused at the first write.
- `bundle validate` is not read-only: it creates the bundle folder in the workspace.
- A bundle deploy builds locally first, so the deploying machine (and the CI runner) needs the build tools.
- Bundles turn jobs and pipelines into reviewable code: schedule, compute and code change through a pull request, not the UI.

**Next**
- Silver pipeline (Mon 30 Nov): `silver.transactions` as a Lakeflow declarative pipeline with expectations generated from the rules file.

## 2026-11-29 (evening) to 2026-11-30: Silver pipeline

**Done**
- `sql/16_governance_customer_key_map.sql`: steward-owned map from customer ID to a random surrogate key, readable by `pii_readers` only. Silver and quarantine carry `customer_key` only: minimise rather than mask (D010, closes O3). R20 added to the rules file.
- `pgms/generate_silver_pipeline.py`: validates the rules file and writes `pipelines/silver_transactions.sql`. Every rule becomes an expectation; error rules become quarantine reasons, warn rules flag columns. NULL counts as a failure.
- Test pipeline first, to separate four unknowns (F031). All passed.
- `silver_transactions` pipeline: Bronze to staged, checked, then `retail.silver.transactions` or `retail.dq.transactions_quarantine`.
- `CTL_PII_COVERAGE` (v3 in `sql/11`) now honours approved exceptions that are within their review date; exception recorded for the key map's `customer_id`.
- D023: stock movements in both directions; free items need a customer. Reason table renamed `ref_stock_movement_reason` (`sql/18`), `found` added.
- `sql/17_silver_evidence.sql`: evidence to rerun after every build.

**Evidence**

| Check | Expected | Result |
| --- | --- | --- |
| Key map: every customer has one key; rerun inserts nothing | 0 rows; 0 inserted | 5,942 keys; rerun 0 inserted: Pass |
| Coverage control before and after the exception | 1 row, then 0 | 1, then 0: Pass |
| Generator on the PC | Byte-identical output | Identical: Pass |
| E1 conservation | Bronze = Silver + quarantine | 1,067,371 = 1,033,019 + 34,352: Pass |
| E2 value | Difference 0 | 0.0000: Pass |
| E3 quarantine rate | 5% or less | 3.22%: Pass |
| Silver against profiling | 1,033,036 distinct lines - 17 test lines | 1,033,019: exact |
| Quarantine against profiling | 34,335 copies + 17 test lines | 34,352: exact |
| Reason overlap | 321 rows fail both duplicate rules | 34,673 reasons on 34,352 rows: the 321 are in-file duplicates inside the overlap days |
| E5 duplicates left in Silver; E6 raw IDs in outputs | 0; 0 | 0; 0: Pass |
| E7 after D023 | free items 61; stock out 3,393 | 61; out 3,393; in 2,550: Pass |
| E1 to E3 after D023 | Unchanged | Unchanged: Pass |

- Stock movements: 96% of stock-in lines and 80% of stock-out lines have no usable reason (not given, unmapped or unknown). The reason gap now covers both directions.
- Line types: product lines carry 18.93M of value; fees, bad debt, manual, discount and sample lines are net negative. Gold must define which lines count as sales.

**Learned**
- Test the unknowns in a throwaway pipeline before the real build, so one error points to one cause.
- A pipeline inherits its run-as identity's row filter and mask. Result 4 of the test pipeline would have been a silent failure in production.
- A temporary view feeding two outputs is computed twice; its expectation metrics double (F031).
- An exception should expire: the control checks `review_by >= current_date()`.
- Two copies of a script drift: the Databricks copy of the evidence script still used a renamed column. Git folders next.

**Next**
- Git folder in the workspace; pipeline reads its source from it.
- Gold part 1 (Tue 1 Dec): `fact_sales`, `dim_date`, `dim_country`; the sales definition by line type.

## 2026-12-01: Gold part 1, and access to it

**Done**
- Git folder reset to match GitHub (no real merge in progress; the banner was UI state).
- One folder per pipeline (D026): `pipelines/silver/`, `pipelines/gold/`. Generator output path updated; regenerated Silver differs only in its header line. Silver repointed and rerun: E1 unchanged.
- `gold_sales` pipeline created (`cf9456d2...`): root `pipelines/gold`, catalog `retail`, schema `gold`. Validate-only run first, then the build.
- Analyst access to Gold moved from a schema-level `SELECT` to named grants (D025, sql/20). Analysts keep `BROWSE` for discovery.
- Incident: Gold dropped by leftover `DROP`s in a scratch tab, found in Query History and rebuilt (F033).

**Evidence**

| Check | Expected | Result |
| --- | --- | --- |
| Validate-only run | 0 errors | 0 errors, 0 warnings: Pass |
| Build | 5 outputs | dim_date 761; dim_country 43; fact_sales 1,025,277; daily_sales 3.2K; daily_other_lines 714: Pass |
| G1 value | Silver = fact + other lines | 18,855,330.198 = 19,347,929.947 - 492,599.749; difference 0: Pass |
| G1b lines | Silver = fact + other + stock movements | 1,033,019 = 1,025,277 + 1,799 + 5,943; 0 unaccounted: Pass |
| G2 | line value = net sales + shipping | 19,347,929.947 both ways: Pass |
| G3 | daily = fact | 0 / 0 / 0: Pass |
| G4 headline | Net = gross + returns + discounts | 19,643,861.64 - 716,462.57 - 12,879.63 = 18,914,519.44; shipping 433,410.51: Pass |
| G5 | Clean joins, unique keys | 0 rows each: Pass |
| G6 | Row filter on 3 tables | 3: Pass |
| G7 as all regions | 43 countries | 43; net 18,914,519.44: Pass |
| G7 as analyst | United Kingdom only | Owner authorization error: fails closed, positive test open (F032) |
| G8 / sql/20 | Analysts reach no internals | Before: SELECT inherited on 6 internals. After: 0, internals present: Pass (F034) |
| Grants after a refresh | 5 named grants | 5: Pass |
| Gold tags | Owner and steward on 5 tables; no `certified`; CTL_TAG_VOCABULARY 0 rows | 10 tags, no `certified`; 0 rows: Pass |

- `dim_date` has 761 rows (1 Dec 2009 to 31 Dec 2011, whole periods); the 739 in sql/12 counts the data range to 9 Dec 2011. Both correct.
- Other lines are net negative (-492.6K): fees -264.9K and bad debt -147.6K, then manual -83.3K. What fees are joins open question 6 (manual lines) for the business owner.
- Certification of `daily_sales` held until G7 passes as a true analyst.

**Learned**
- A shared root folder makes one pipeline list another's file as Excluded; give each pipeline its own folder.
- `SHOW GRANTS ON TABLE` shows direct grants only. Use `information_schema.table_privileges.inherited_from` to see inherited access.
- A schema-level grant covers tables you never meant to share, including pipeline internals. Grant by name.
- With one identity, an access test where the tester owns the object proves little. Name the limit rather than claim a pass.
- Scratch tabs outlive the task they were opened for. Destructive statements belong in run-once files.
- Query History gives statement, source file, user and time: enough for a root cause in minutes.

**Next**
- Gold part 2 (Wed 2 Dec): `dim_product` as type 2 slowly changing dimension, `dim_customer`.
- Certify `daily_sales` once G7 passes under a non-personal pipeline owner (16 Dec).

## 2026-12-05: Gold part 2, product and customer dimensions

**Done**
- Profiled how descriptions and customer countries change (sql/21) before designing the dimensions.
- `dim_product`: type 2 history of the description, with a version only when the month's most frequent description on priced sale lines changes (D027). `product_description_alias` keeps every variant for stewards (F036).
- `dim_customer`: type 1, one row per surrogate key, home country, multi-country flag, first and last purchase; row filter on home country.
- `fact_sales` now carries `product_key`, joined on code and date range.
- AUTO CDC parked to 10 Dec: in SQL it reads a stream, and Silver is a materialized view. A second build from the streaming Bronze will be compared with this one.

**Evidence**

| Check | Expected | Result |
| --- | --- | --- |
| Profiling D2, line by line | | 595 codes change 4,931 times; 420 flip back and forth |
| Profiling D4, monthly signal | Close to 427 (one change per name) | 437 changes; 8 codes flip |
| Dry run, then build | 0 errors; 8 outputs | 0 errors; dim_product 5.2K, product_description_alias 5.4K, dim_customer 5.9K: Pass |
| P1 fact after the product join | 1,025,277 lines; 0 without product | 1,025,277; 0: Pass |
| P2 validity dates | No gap, overlap, double current version or duplicate key | 0 rows each: Pass |
| P3 history size | Product changes = D4 | 437 over 4,725 codes; plus 14 product codes with no priced sale line, 3 postage, 1 discount: 4,743 codes |
| P4 22952 | One real change | 72 cake cases to 30 Sep 2010, 60 from 1 Oct 2010: Pass |
| P5 alias | Variants per code | 5,391 variants, 4,743 codes, 595 with variants (= D1): Pass |
| C1 customers | 5,940; 13 multi-country; 0 duplicates; 0 missing | 5,940 = 5,940; 13; 0; 0: Pass |
| Analyst grants | 8 named, none inherited | 8, NONE: Pass. Grants on fact_sales and daily_sales survived a full recompute |
| Tags | Owner and steward on the 3 new tables; CTL_TAG_VOCABULARY 0 rows | Applied; 0 rows: Pass |

**Learned**
- Profile change before keeping history: here a line-level type 2 would have recorded spelling noise as about 4,900 product changes. Govern the attribute first.
- A date-range join to a type 2 dimension is where rows are lost or doubled; test the fact count and the validity dates together.
- Named grants (D025) worked as intended: the three new tables were unreadable to analysts until granted.

**Next**
- Lineage walk and a staged upstream change (plan, 3 Dec).

## 2026-12-05 (evening): lineage walk

**Done**
- Walked lineage for `gold.daily_sales` back to the Bronze landing volume, at table and column level, and compared column lineage for `price` with a code search of both pipelines.

**Evidence**

| Check | Expected | Result |
| --- | --- | --- |
| Table lineage to the source | Bronze, reference tables, key map, landing volume | All shown |
| Column lineage through temporary views | Bronze `quantity`, `price` to Silver `line_value` | Shown |
| Row-level `CASE` dependency | Bronze `price` to the stock-movement and free-item flags | Shown (6 Silver columns) |
| `WHERE` filter dependency | Silver `price` to `dim_product` | Not shown at column level; table edge exists (F037) |
| Aggregate `CASE` dependency | Silver `price` to `alias.sale_lines` | Shown |
| Current edges only | No stale entries | Two from the 30 Nov misconfiguration still listed (F037) |

**Learned**
- Lineage is observed history, not design: check the last-activity date.
- Column lineage follows calculations and `CASE` conditions, even inside aggregates, but not `WHERE` filters. Impact analysis = table lineage for scope, column lineage to prioritise, code search to confirm.
- The live rename test moves to 10 Dec (schema drift on a copy): renaming a Delta column needs column mapping, a format upgrade not worth making on the real Bronze.

**Next**
- Audit and controls register (plan, 4 Dec).

## 2026-12-05 (evening): audit and controls register

**Done**
- `docs/controls_register.md` v1: 25 controls in five groups (access and protection, ownership and metadata, data quality, reconciliation, change and audit), each with objective, type, owner, evidence query and last result, plus known gaps.
- `sql/23`: audit and lineage system-table queries (A1 to A4) and a new control, `CTL_METADATA_NO_SENSITIVE` (D4), because analysts hold `BROWSE` (D025).

**Evidence**

| Check | Expected | Result |
| --- | --- | --- |
| A0 system tables available | Rows in both | Audit 119,674 events; table lineage 733: Pass |
| Audit volume | Mostly look-ups | About 90% in 25 look-up and permission-check actions; tag look-ups for the ABAC policy alone 37,235 |
| A1 readers of `daily_sales` | Attributable | 2 reads, both evidence queries on 1 Dec |
| A2 writers to Gold | Only `gold_sales` since 1 Dec | Pass. Older writers all 30 Nov: the SQL-editor run, 5 system pipelines it created, Silver while misconfigured |
| A3 permission changes | Attributable | 1 Dec schema REVOKE and 5 named grants; 5 Dec 3 named grants: Pass |
| A4 drops | 1 Dec incident visible | 5 views dropped 12:31 IST; backing tables at the 13:58 rebuild (F033 corrected) |
| D4 sensitive metadata | 0 rows, and able to fire | 0 rows; pattern test flags a fake ID and email: Pass |

**Learned**
- The audit log is complete but mostly noise; tag-based policies generate most of it. Review targets specific actions.
- System tables lag; Query History is immediate. Use both: one to react, one to evidence.
- Test that a detective control can fire before trusting its 0 rows.
- The audit log reconstructed the whole 30 Nov sequence after the fact, down to which pipeline wrote which table.

**Next**
- DQX checks (plan, 7 Dec).

## 2026-12-05 (late): DQX smoke test, ahead of 7 Dec

- DQX 0.17.2 installs and runs on serverless; R14 accepted as a `sql_expression`; the split quarantines made-up bad rows with the failing check named (F038).
- Databricks writes the notebook environment into the file; the repo copy now carries the same block, pinned, so runs and pulls don't conflict.
- Learned: prove a split or control can fail before trusting a clean result; pin library versions so an upgrade is a visible commit.

## 2026-12-07: DQX with the governed rules

**Done**
- The generator now writes three outputs from the one rules file: the pipeline SQL (unchanged, byte-identical), DQX checks (`rules/generated/silver_transactions.dqx.yml`, 16 error and 4 warn) and the rule-to-CDE mapping (`docs/generated/rule_cde_mapping.md`).
- `notebooks/25_dqx_rules.py` applies the DQX checks to the pipeline's own staging view, lifted from the generated SQL, and compares with the pipeline rule by rule.

**Evidence**

| Check | Expected | Result |
| --- | --- | --- |
| Checks validate | 20, no errors | 20 (16 error, 4 warn); has_errors False: Pass |
| Staging rows | 1,067,371 | 1,067,371: Pass |
| Rows without and with errors | 1,033,019 and 34,352 | 1,033,019 and 34,352: Pass |
| Error reasons, rule by rule | Difference 0 | duplicate_in_file 12,133; source_overlap 22,523; test_record 17; all 0: Pass |
| Warnings, flag by flag | Difference 0 | country_not_iso 2,513; is_free_item 61; price_inconsistent 2; non_trading_day 0; all 0: Pass |
| DQX built-in split | 1,033,019 + 34,352 | 1,033,019 + 36,928: warn-only rows copied to quarantine (F039) |

**Learned**
- Generated from one source, two engines enforce identical rules; the differences are in routing and evidence, not in the rules (D028).
- A library's split is a design choice to test, not assume: here it would have broken conservation.
- In a Databricks notebook the working directory is the notebook's folder; ordinary Python uses the launch folder, which is why the generator uses `__file__`.

**Next**
- Gate job (plan, 8 Dec).

## 2026-12-07 (part 2): promotion gate

**Done**
- `retail.dq.gate_results` (append-only) and job `silver_gold_gate`: silver_build → dq_checks → gate (If/else) → gold_build or gate_stopped (D029).
- Broken-input test with `sql/25`: 60,000 tagged bad rows into Bronze, run, removed, rerun.

**Evidence**

| Run | Quarantine rate | gate_pass | Gold |
| --- | --- | --- | --- |
| manual (notebook) | 0.032184 | true | not run |
| 808507603632041 | 0.032184 | true | built |
| 594503471680821 (60,000 bad rows) | 0.083692 = 94,352 / 1,127,371 | false | excluded; run Failed by gate_stopped |
| 595452706646013 (after clean-up) | 0.032184 | true | built |

- `job_run_id` in each row matches the run ID on the job page.
- DELETE on `gate_results` refused (`DELTA_CANNOT_MODIFY_APPEND_ONLY`).
- RESTORE of Bronze refused by the row filter (F040); DELETE by `_source_file` removed exactly 60,000 rows; Bronze back to 1,067,371.

**Learned**
- A gate is proven only when it has stopped something; the false branch matters more than the true one.
- Write the evidence before the decision, keyed by run ID.
- Row-level security costs time travel; lineage columns are the recovery path.
- Don't accept suggested table-update triggers on a job's own tables: it loops.

**Next**
- DQX profiler (plan, 9 Dec).

## 2026-12-12: DQX profiler

**Done**
- `notebooks/28_dqx_profiler.py`: profiled the staging view (all 1,067,371 rows, 11 columns), generated 16 candidate checks, ran them on the same data, profiled Silver for comparison.
- `docs/rule_review_log.md`: every candidate decided with a reason (D030).

**Evidence**

| Check | Result |
| --- | --- |
| Rows profiled | 1,067,371 (full table, not the default sample) |
| Candidates | 16, all valid, all `error` |
| Candidates flagging rows | 3 ranges: quantity 1,266, line_value 1,127, price 634; the other 13 flagged 0 |
| Decisions | 0 accepted, 13 covered by governed rules, 3 overfitted (to monitoring) |
| Ranges vs true values | quantity −509 to 529 vs −80,995 to 80,995 (outliers removed, F041) |

**Learned**
- A profiler gives statistics, not business rules; its limits move with the sample.
- The rules a profiler can't see (cross-column, reference data, duplicates, business formats) are the ones that carry the governance.
- A clean cross-check is evidence too: the governed rules had no single-column gap.

**Next**
- Auto Loader, schema drift, rename on a copy, AUTO CDC comparison (plan, 10 Dec).

## 2026-12-12 (part 2): Auto Loader and schema drift

**Done**
- Daily file feed: notebook 29 splits Bronze into 604 files, one per trading day; notebook 30 drops days into the landing folder.
- Pipeline `bronze_stream`: streaming table `retail.bronze.transactions_stream` loaded by Auto Loader (D031).
- Schema drift test with three labelled files (notebook 31), then removed and Full refreshed.

**Evidence**

| Check | Result |
| --- | --- |
| First load, 7 files | 17,274 rows; after the whitespace fix 0 / 0 value differences with Bronze |
| Run with no new files | 0 bytes of data read; table unchanged |
| 6 new files | only those read (14,837 data rows); first 7 unchanged; 0 / 0 differences |
| Backfill to 30 Nov 2011 | 583 files; 1,019,322 rows = expected |
| Drift A, added column | rescued on 100 rows; no Silver failure |
| Drift B, renamed column | price NULL on 100; rescued with file path; R07 would quarantine all |
| Drift C, quantity `24.0` | not visible in Bronze; R04 would quarantine all |
| After cleanup and Full refresh | 1,019,322 rows |

**Learned**
- Counts can all match while values are wrong: the CSV writer trimmed spaces and only `EXCEPT ALL` caught it (F042).
- Auto Loader matches columns by name and keeps what doesn't fit; the gap is that nobody is told (F043).
- Structure, content and volume are caught by different controls: rescue, rules, gate.
- Widgets keep their first value; a plain variable with a job-parameter override is simpler (notebook 30).

**Next**
- AUTO CDC: product history (type 2) from the streaming Bronze, compared with `dim_product` (plan, 10 Dec, part 3).

## 2026-12-13: AUTO CDC compared with the window-function history

**Done**
- `pipelines/bronze_stream/product_description_cdc.sql`: change events from the streaming Bronze (same filters and normalisation as dim_product) and `gold.dim_product_cdc` built with `AUTO CDC ... STORED AS SCD TYPE 2`.
- `sql/26`: ownership exceptions and tags for the three pipeline-built tables, grants check, comparison queries.

**Evidence**

| Check | Result |
| --- | --- |
| Events | 993,524 lines, 4,728 codes, 5,375 code-description pairs |
| AUTO CDC | 9,649 versions, 4,921 changes, 4,728 current rows |
| Hand count (LAG, same order) | 4,921 changes: matches |
| dim_product (monthly signal) | 5,180 versions, 437 changes, 407 codes with history |
| Code 22952 | 129 CDC versions alternating 72 / 60 cake cases; 2 versions in dim_product |

**Learned**
- AUTO CDC is correct and still the wrong choice here: it keeps every switch between spellings in use at the same time. Define the change signal first (D027 addendum, F044).
- The sequence column decides "newer", and ties must be broken deterministically; the versions are then stamped with that value, so plan for the dates consumers need.
- A stream-static join looks up the reference table at load time; reclassifications need a Full refresh to reach history.

**Next**
- Monitor: day-by-day replay of 1 to 9 Dec 2011 through Auto Loader, volume and freshness checks, and the rescued-data control from F043 (plan, 11 Dec).

## 2026-12-13 (part 2): daily monitor

**Done**
- `sql/27`: `retail.dq.monitor_results` and `retail.dq.monitor_profile`, append only, versioned.
- `notebooks/32_daily_monitor.py`: 12 checks plus a daily numeric profile (D032).
- Job `feed_monitor_daily` (drop → load → monitor) replayed 1 to 9 Dec 2011, one run per day; job `monitor_recheck` (For each) re-checked all nine days with version 2 in one run.
- Controls register: DQ-05 to DQ-09.

**Evidence**

| Check | Result |
| --- | --- |
| Traceability | One job run ID per replayed date; 30 Nov `manual` |
| Closed day | Saturday 3 Dec 2011: freshness pass, no data expected |
| v1 | 10 warns, 8 alerts over 9 days; 9 Dec false high alert from a metric that ignored cancellations |
| v2 | 13 warns, 5 alerts; 9 Dec alerts low, the real partial day (net sales −52%, lines −47%) |

**Learned**
- A monitor metric must use the business definition, or it alerts on noise and hides the signal (F045).
- Line-level mix swings with one large invoice; measure mix by invoice.
- Tuning on the days you judge by is overfitting; validate on a holdout.
- Versioning the checks makes tuning itself evidence.

**Next**
- Incidents: four severity tiers and two staged incidents from detection to post-mortem (plan, 14 Dec). Monitor v3 with the dashboard (21 Dec).

## 2026-12-13 (part 3): incidents

**Done**
- `docs/incidents.md`: severity model (four tiers, classification rules, rule 2 corrected in triage), post-mortem template, two post-mortems (D033).
- INC-001 (Sev 2): a day resent under a new name loaded twice; detected by the monitor's volume checks in 3 min 14 s; fixed by removing the file and a Full refresh. New control: duplicate-file check, monitor v2.1 (F046).
- INC-002 (Sev 1): a day of negative prices passed the gate (3.54% overall) and disappeared from Gold; no control detected it. New control: gate check T04, quarantine share per business date (F047).

**Evidence**

| Check | Result |
| --- | --- |
| INC-001 detection | volume alerts +126% lines, +137% net sales, run 312153786433430 |
| INC-001 new control | duplicate_file alert naming both files, run 832571894396106 (after an ARITHMETIC_OVERFLOW fix) |
| INC-002 impact | Gold lost 15 Nov 2011: £57,972.72, 3,383 lines, run 632370597984140 |
| INC-002 new control | T04 passed clean (run 321293600252369, worst 0.058824); failed the replay (run 666831331941965, 0.993033); Gold kept the day |
| Restores | stream 1,044,848 rows, 604 files; Bronze 15 Nov no negative prices; gate 34,352 quarantined |

**Learned**
- Simulated incidents aimed at a control's weakest assumption find gaps that normal runs never show.
- A total can look healthy while a slice consumers rely on is broken; gate on the slices.
- A control is proven only by catching the failure it exists for, and by staying quiet on clean data.
- Missing data can look like normal data.

**Next**
- CI and the bundle (plan, 15 Dec): pull requests, tests on the rules file and generator, dev and prod targets, evidence checks as a gate before prod.

## 2026-12-14: platform facts and source provenance

**Done**
- Region and time zone: the metastore is `aws:us-east-2` (assigned by Databricks on Free Edition); the session time zone defaults to UTC (F048).
- Business date depends on the session time zone when derived from `invoice_ts`; measured, then decided to derive it once in Silver and pin UTC in job and pipeline config (F049, D034).
- Non-human identities: a platform-created "Notebook System Service Principal" (`80a27285-c5dc-4e88-905d-35f9368d3c11`, home folder created 30 Oct 2026). Not listed under Identity and access (0 service principals); no grants or ownership on `retail` at catalog, schema or table level. Catalog-level grants on `retail` are held by groups only. "Add service principal" is available, to be tested on 16 Dec.
- Source provenance: recorded a SHA-256 checksum of the original source file in the landing volume.

**Evidence**

| Check | Result |
| --- | --- |
| `current_metastore()` | `aws:us-east-2:e26379e8-0a48-43fd-9b5b-9b067ca93ac2` |
| 8 / 9 Dec 2011 lines by `to_date(invoice_ts)` | UTC 4,907 / 1,626; Asia/Kolkata 4,665 / 1,881 |
| Lines at or after 18:30 UTC (change date in IST) | 16,237 lines on 122 days |
| Service principal grants and ownership on `retail` | 0 rows (catalog, schema, table) |
| SHA-256 of `/Volumes/retail/bronze/landing/online_retail_II.xlsx` | `bcbe73b35f5b7babf197fb0cb983a11f5d9ff929078d4aa53d171b1f2df2e980` |

**Learned**
- Data lives in a regional metastore; workspaces are attached to it and see its catalogs. Binding narrows which workspaces see a catalog; grants decide who can read it. Across metastores, data moves only by sharing (`samples` arrives that way).
- A TIMESTAMP is an instant; the session time zone changes how it is shown and what `to_date()` returns.
- Provenance needs evidence: what file, from where, when, and its checksum.

**Source provenance**

| Item | Value |
| --- | --- |
| Source | UCI Machine Learning Repository, dataset 502 "Online Retail II" (https://archive.ics.uci.edu/dataset/502/online+retail+ii), DOI 10.24432/C5CG6D, creator Daqing Chen, donated 20 Sep 2019 |
| Source row count | 1,067,371 instances, equal to the Bronze total reconciled on 2 Nov |
| Downloaded | `online+retail+ii.zip` (43.5 MB), 1 Nov 2026 23:52 IST, to `D:\SK\projects\LakeHouse_working_dir\raw_data` |
| Extracted | `online_retail_II.xlsx` (43.5 MB), file date 2 Nov 2026 12:42 IST |
| Uploaded | Catalog Explorer, "Upload to this volume", to `/Volumes/retail/bronze/landing/` |
| SHA-256 in the volume | `bcbe73b35f5b7babf197fb0cb983a11f5d9ff929078d4aa53d171b1f2df2e980` |
| SHA-256 of the local copy | identical (`certutil -hashfile`, 14 Dec 2026): the volume holds the downloaded file unchanged |
| Licence | Creative Commons Attribution 4.0 International (CC BY 4.0): sharing and adaptation allowed for any purpose with credit to the source |

**Next**
- Credit the source (dataset, creator, DOI, licence) in the README and in any shared or published data (22 and 23 Dec).

## 2026-12-14 (part 2): CI and branch protection

**Done**
- `tests/test_rules_and_code.py`: 38 checks. Rules file valid, and the validator rejects 7 kinds of broken rule; generated pipeline SQL, DQX checks and CDE mapping match the rules file (DQ-02); every rule reaches the pipeline; no date derived from `invoice_ts` outside Silver (D034); every `.py` compiles; notebooks keep the workspace format.
- `.github/workflows/ci.yml`: runs the checks on every pull request and push to `main`; read-only, no secrets. `requirements-dev.txt`, `pytest.ini`.
- `pgms/Excel_to_CSV.py` rewritten as notebook source (same logic): the first thing CI caught.
- Ruleset `protect-main`: pull request required, check `rules-and-code` required and up to date, merge commits only, no force push or deletion, no bypass (D035).
- PR #1 merged as 9d9df94.

**Evidence**

| Check | Commit | Result |
| --- | --- | --- |
| First CI run | 5f53edb | Fail: pytest collected notebook `31_schema_drift_test.py` (F050) |
| Collect from `tests/` only | 176c6c5 | Pass, 38 checks |
| Actions on Node 24 (checkout v6, setup-python v6) | e8f789a | Pass, no deprecation warning |
| Red test: hand edit to generated SQL | ea9e122 | Fail as intended: 1 failed / 37 passed, names the file and the fix |
| Revert of the red test | 15a2297 | Pass |
| Direct push to `main` | 3979af1 (local, discarded) | Rejected: GH013, pull request required, check `rules-and-code` expected |
| Merge | 9d9df94 | PR #1 merged with 1 check passed |

**Learned**
- A branch is a version of the whole folder, not a folder; `main` changes only by an approved pull request.
- CI on a clean machine finds what a local run hides (a test pattern, a file that only worked as notebook cells).
- A control is proven by a red run and a green run, recorded by commit.
- Protection that exempts the admin is not protection; leave the bypass list empty.
- Order matters: merge, then pull, then delete the branch.

**Next**
- Bundle (`databricks.yml`) with dev and prod targets, UTC pinned in job and pipeline config (D034), evidence gate before prod.

## 2026-12-17: bundle, prod adopted

**Done**
- `databricks.yml` and `resources/` (2 jobs, 3 pipelines) written from the exported definitions; prod target only, `mode: production`, deploy from `main` (D036).
- UTC pinned in every pipeline's configuration and in the 4 job notebooks (D034). CI: 9 bundle checks (47 in all).
- PR #3 merged; on `main`: validate, 5 binds, deploy, gate job run, branch-guard test.
- Dev target designed, not built: `docs/ci_design.md`.

**Evidence**

| Check | Result |
| --- | --- |
| `bundle validate -t prod` | OK after removing the deprecated `development` field (3 warnings, then 0) |
| Binds | 5 plans, updates only: UTC configuration, bundle ownership, paths to `.bundle/…/prod/files`, default edition |
| `bundle deploy -t prod` | 0 created, 5 changed, 0 deleted; 27 files |
| Job notebook paths | `/Workspace/Users/sravan8030@gmail.com/.bundle/governed-retail-lakehouse/prod/files/notebooks/26_gate_checks`, `27_gate_stopped` |
| Gate job run 770695644753440 | Success in 2 min 38 s; quarantine 0.032184, worst day 2011-01-16 at 0.058824, T04 and gate pass (same as 13 Dec) |
| Deploy from `test-branch-guard` | Refused: not on the right Git branch, expected main |

**Learned**
- Bind adopts existing objects with their history; read its plan before confirming, and stop on any recreate.
- `fetch` downloads; `pull` also moves your branch. Check `git status` before you trust the folder.
- A guard that prints how to bypass it (`--force`) is not the control; who may deploy is.
- Prod should run a deployed snapshot, not a Git folder anyone can pull or switch.

**Next**
- 16 Dec row: service principal as deployer and run-as identity, secrets, Terraform for grants and tags, CODEOWNERS.

## 2026-12-17 (late) to 2026-12-18: prod runs as a service principal

**Done**
- Service principal `retail-deployer` created; member of `retail_data_engineers`, `pii_readers` and `retail_all_regions`. Bundle `run_as` set to it; explicit bundle permissions (deployer CAN_MANAGE, service principal CAN_RUN, stewards CAN_VIEW) (D037).
- Five failures fixed one at a time, each from its error message (F052): the `servicePrincipal.user` role for the deployer; CAN_RUN instead of CAN_VIEW (PR #6); schema-level SELECT for the engineers and USE SCHEMA on `governance` for `pii_readers`; EXECUTE on the row filter function (`sql/28`).
- CI: prod must run as a service principal (48 checks).

**Evidence**

| Check | Result |
| --- | --- |
| Deploy with run_as service principal | Refused: deployer lacked `servicePrincipal.user` on it; then deployed |
| Run 401602308209386 | Failed: no Run permission on pipeline 555c75cb (CAN_VIEW); fixed by PR #6 |
| First run after CAN_RUN | Pipeline initialisation failed: no SELECT on `silver.ref_stock_code` (job task showed Running for 10 min) |
| `sql/28` step 3 | 11 schema privileges for the two groups, as intended |
| Gold build | Failed on 4 filtered tables: no EXECUTE on `governance.filter_country`; granted (step 2b) |
| Run 1099482812601248 (repaired) | Success: Silver 52 s, gate pass, Gold 1 min 22 s |
| Gate row | Quarantine 0.032184, worst day 2011-01-16 at 0.058824, T04 and gate pass (unchanged) |
| Analyst named grants on Gold | 8 of 8 |
| Row filters on Gold | 4 of 4 (`filter_country`) |
| Silver to Gold value | Difference 0.0000 |
| Owners | 27 pipeline objects now owned by the service principal |
| MD-01 without exceptions | Only the 3 `dq.audit_*` views person-owned (pipeline tables gone) |
| MD-01 exceptions | 26 retired (expired, reason appended, history kept); 3 active, due 22 Feb 2027; so the control returns 0 rows |

**Learned**
- Removing the person from a run is the only way to find out what the run really needs.
- Owning a schema is not reading it; using an identity is a separate right from creating it.
- Changing a pipeline's run-as moves ownership of its tables.
- Read the pipeline's own page when a job task runs long.
- Never commit on `main`: branch first, even for a hotfix.

**Next**
- Step 2: can the service principal have an OAuth secret on Free Edition? Then deploy on merge from CI.

## 2026-12-18: deploy on merge as the service principal

**Done**
- GitHub environment `prod`: deployments from `main` only, required reviewer, administrator bypass off.
- `.github/workflows/deploy.yml`: on push to `main`, rerun the checks, then (after approval) authenticate as `retail-deployer`, prove the identity from `bundle validate`, deploy, and run the gate job. CLI pinned to 1.32.0, setup action to a commit.
- OAuth secret, 90 days, scopes `workspace`, `jobs`, `pipelines`, `access-management` at Full access; stored only in the environment.
- Bundle root and state moved to the service principal's home; re-bound there (local cache set aside first).
- One-time admin steps: bootstrap deploy to give the service principal CAN_MANAGE; `set-permissions` to make it owner of the two jobs. Pipelines stay owned by their creator (metastore owner is "System user").
- Last step: only the service principal has CAN_MANAGE (D038); CI check that no person can manage prod.

**Evidence**

| Check | Result |
| --- | --- |
| Deploy #1 (PR #8 merge) | Waiting, then rejected at the approval gate; deploy job never ran |
| Deploys #2 and #3 | Failed at validate: CLI could not get a token (asks for all-apis) |
| Diagnostic | `all-apis`: 403 access_denied. First secret had only `bundle-deployments:read`, `unity-catalog:read` |
| After scoped profile, before bootstrap | Deploy: no Edit permission on the pipelines (5 failed, 0 changed) |
| After bootstrap | Permissions: token lacked `access-management` |
| After the scope | Permissions: only workspace admins can change the owner |
| Ownership | Jobs: `set-permissions` to the service principal. Pipelines: refused, "Only metastore admins can change pipeline owner"; metastore owner "System user" |
| `bundle plan` from a clean checkout | 5 updates, 5 permission sets added, 0 deletes |
| Final deploy run | `all-apis` 403; four scopes 200 granted; `User: 42038da6-b58c-4b11-b8e2-b4a8ca440310`; 0 created, 5 changed, 0 deleted; gate job run 809788466022212 success, 3 min 8 s |

**Learned**
- The deploying identity can't give itself deploy rights; the first grant is an admin's, then automation owns it.
- A scoped secret needs the client to ask for those scopes; the default ask is everything.
- Scopes and their levels are fixed when a secret is made: check them before Generate.
- Merge and release are separate gates: code review and CI, then an approval before prod.
- Change one thing at a time: the pipeline-owner fix was proven before human CAN_MANAGE was removed.
- Check effective permissions, including inherited ones: a removed right can come back through a folder.
- Git Bash rewrites arguments that start with `/`: `export MSYS_NO_PATHCONV=1` for workspace paths.

| Person's CAN_MANAGE removed (CI deploy) | 0 created, 7 changed (job permissions); gate run 50515093169364 success |
| `jobs get-permissions` after it | Person still CAN_MANAGE, inherited from `/directories/1103234665382236` (the person's home folder, where the jobs were created) |
| Jobs moved to the bundle folder (`parent_path`, by admin) | Service principal IS_OWNER, stewards CAN_VIEW, admins inherited; no person |
| `prod` folder sharing | retail-deployer Can Manage, stewards Can View, Admins inherited |

| Deploy #8 (PR #15) | Green, 4 min 19 s; afterwards `jobs get-permissions`: no person. The move to the bundle folder survives a deploy |
| CODEOWNERS | Map by path with the intended group for each (D039, CH-08); CI checks paths and owners (52 checks). Not enforced: one maintainer |


## 2026-12-18 (part 2): grants as code (Terraform)

**Done**
- Inventory of direct grants on `retail` from the `information_schema` privilege views (73 rows; 30 on `information_schema` left to the platform).
- `infra/terraform/`: `grants.tf` (43 grants, 19 objects, authoritative, source script per object), `imports.tf`, `versions.tf` (profile `retail`); state and plans git-ignored, lock file committed (D040).
- CI: `terraform` job runs `fmt -check` and `validate` on every pull request, no credentials.

**Evidence**

| Check | Result |
| --- | --- |
| `terraform plan` before adoption | 19 to import, 0 to add, 0 to change, 0 to destroy |
| Apply of the saved plan, then plan | No changes |
| Red test: manual `GRANT SELECT` on `gold.daily_sales` to stewards | plan: 1 to change, the stewards' grant to be removed |
| Apply of the saved plan | Grant removed; `SHOW GRANTS`: analysts' table grant only, stewards through the gold schema |

**Learned**
- Authoritative grants make the code the whole truth: drift shows, and a missing line would revoke, so plan first.
- Adopt with import, like bundle bind: no grant changed to bring it under code.
- `SHOW GRANTS` on a table mixes table and schema grants; read the ObjectType column.

| Exercise: owners read `governance.country_access` (done by hand in `grants.tf`, PR #18) | First plan: schema change correct, but "Cannot import non-existent remote object" for the table (it had no grants, so nothing to import); `imports.tf` removed after adoption; plan 1 to add, 1 to change, 0 to destroy |
| Apply from `main`, saved plan | 1 added, 1 changed, 0 destroyed; then No changes (20 objects managed) |
| Least privilege | `SHOW GRANTS`: owners SELECT on `country_access`; `customer_key_map` still `pii_readers` only |

- Import blocks are for adoption only: once the objects are in state, remove them, or every new grant is mistaken for an import.
- A full access change: request, two lines with reasons, predicted plan, PR with the plan attached, merge, apply of the saved plan, verify.

**Next**
- 17 Dec row: ODCS contract for `gold.daily_sales`.
- Later: schema owners and tags in Terraform; Terraform identity, remote state, scheduled drift check.
- 16 Dec row remainder: Terraform for grants and tags; CODEOWNERS.

## 2026-12-19: data contracts (ODCS)

**Done**
- `contracts/daily_sales.odcs.yaml`: ODCS v3.1.0, `active` 1.0.0. 14 columns with business names, physical types from `DESCRIBE`, key (business date, country), CDEs; five SQL quality checks plus the gate; SLA; team, roles, support (D041).
- `contracts/transactions_feed.odcs.yaml`: `proposed` 0.1.0. Eight columns in order, one file per trading day, resend replaces the original (INC-001 action).
- Official ODCS v3.1.0 JSON schema kept in `contracts/schema/`. CI: 4 checks (56 in all), both contracts valid, columns equal the Gold SQL and the monitor's expected layout (DC-01).

**Evidence**

| Check | Result |
| --- | --- |
| ODCS validation | Both contracts 0 errors |
| Red test (scratch copy) | Renamed contract column, changed feed header, invalid apiVersion: 3 checks failed |
| `daily_sales` facts | 2009-12-01 to 2011-12-09, 3,200 rows, 43 countries |
| Contract checks on the live table (DC-02) | Unique date and country 0; net-sales identity 0; Silver reconciliation 0; rows on closed days 0; trading days with no rows 0 |

**Learned**
- One contract per boundary: each promise sits with the party that makes it, and an unsigned promise stays `proposed`.
- A contract is a control only if CI ties it to the code it describes.
- Writing the contract found a mislabelled column comment (`country`) and measures with no catalog comment (F055).

**Next**
- Run the contract checks after each gate run; correct the `country` comment at source.
- 18 Dec row: privacy lifecycle (erasure and retention).

## 2026-12-19 (part 2): right to erasure

**Done**
- Erased one customer (`customer_key` 2878, chosen at random; the ID appears nowhere in this repo) by deleting their lines, not anonymising them (D042).
- `notebooks/35_erase_customer.py`: by key only, ID never printed, dry run by default; started from a runner notebook with `dbutils.notebook.run` and explicit parameters, so the reviewed code is unchanged and each run records its parameters.
- Order: feed and staging files rewritten; `.xlsx` and yearly CSVs deleted (checksum above, 14 Dec); batch Bronze; key map; full refresh of `bronze_stream`; gate job; verification; `REORG ... APPLY (PURGE)`.
- Erasure and retention sections in `data_protection.md`; controls PR-01 to PR-03; findings F056 to F059.

**Evidence**

| Check | Result |
| --- | --- |
| Inventory before | 18 locations: landing CSVs 33 + 1, feed 15/17/1, staging 15/17/1, batch Bronze 33 + 1, stream 15/17/1, key map 1, Silver 33, quarantine 1, `fact_sales` 33, `dim_customer` 1 |
| Dry run | Matched the inventory: 3 + 3 files with 15, 17 and 1 lines; 3 files to delete; 34 Bronze rows; 1 key-map row |
| Real run | Same figures; inventory after: files, batch Bronze and key map clean; derived tables unchanged until rebuilt |
| Rebuild | `bronze_stream` full refresh (run df3c7116); gate run 488459321886951 succeeded, 1,067,337 rows written |
| Verification | Key 2878 in Silver, quarantine, `fact_sales`, `dim_customer`, key map: 0. R20 sentinel: 0. Bronze 1,067,337 = Silver + quarantine 1,067,337 |
| Delete metrics | Bronze v10: 34 rows, 0 files rewritten, 2 deletion vectors. Key map v5: 1 row, 0 files, 1 deletion vector |
| Time travel | Bronze refused (row filter, F057); key map refused (version older than 7 days, F059) |
| Purge | REORG: Bronze v11, 2 files rewritten; key map v6, 1 file; all deletion vectors removed |

**Learned**
- Erasure is finished only when every derived copy is rebuilt; deleting the source and stopping is half an erasure.
- `DELETE` is logical on Delta (deletion vectors, F058): physical removal needs REORG PURGE, then VACUUM after the retention period. A DSAR answer states dates for live data, files and logs.
- The optimiser turned the ID, passed through a temp view, into a literal in the Delta log (F056). The privacy of a procedure includes what the platform records about it.
- Several things block time travel (row filter, retention), and none of them is erasure.

**Next**
- PC: delete the exported history CSVs (one holds the ID). The downloaded zip and `.xlsx` are kept as a reference copy of the public source, recorded as an exception in `data_protection.md` section 8. Commit these docs.
- Owners choose retention from the candidates (section 9).
- 26 Dec or later: VACUUM Bronze and the key map. About 18 Jan: confirm the log entry is gone; test the semi-join delete.

## 2026-12-22: metric view, and the analyst test explained

**Done**
- README brought up to date (status, layout, where the evidence is).
- Metric view `retail.gold.sales_metrics` (`sql/29`, D043): 13 measures on the line-level fact, with comments and synonyms; owner `retail_data_owners`; analysts' SELECT through Terraform. Return rate and average invoice value (net sales per sale invoice, owner's choice) added to `definitions.md`.
- Analyst test of the row filter rerun; cause of F032 found (F061). A deploy broke during the test (F062).

**Evidence**

| Check | Result |
| --- | --- |
| E1 view against `daily_sales`, by day and country | 0 rows (RC-07) |
| E2 customers, Dec 2009 | 952 view, 1,353 summed from days (+42%) |
| E3 return rate | 3.65% view, 5.09% average of daily rates (+40%) |
| E4 countries, all-regions reader | 43 = 43 |
| Owner | `retail_data_owners`, type METRIC_VIEW |
| Analyst only (all-regions false) | `daily_sales`, `fact_sales` refused (owner authorization); `dim_date` 761 rows |
| Engineers SELECT on `country_access` (Terraform, 1 change) | No change in the result; revoked again |
| Deploy #18 | Failed while the developer was out of groups; passed on re-run |

**Learned**
- Non-additive measures belong in a semantic layer computed from lines, not in a daily table.
- `SHOW GRANTS` shows a non-owner only the grants that concern them: run access reviews as an owner.
- A pipeline's materialized views check access as the pipeline owner, so the tester and the owner must be different identities; on Free Edition they can't be.
- A grant made to fix something it didn't fix is removed, not left.

**Next**
- Revoke the engineers grant (`terraform plan`: 1 to change). Commit on `metric-view-evidence`.
- 21 Dec row, part 2: AI/BI dashboard on the metric view.
